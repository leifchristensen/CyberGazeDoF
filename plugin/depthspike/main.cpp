// CyberGazeDoF depth spike, step 2a (read-only). Finds which depth texture holds the scene by counting draw calls
// per depth texture, and tracks each one's last resource state (needed for a later safe readback).
// Hooks: Device::CreateDepthStencilView, CopyDescriptors(Simple); CommandList::OMSetRenderTargets, DrawInstanced,
// DrawIndexedInstanced, ResourceBarrier. Changes no game behaviour. Log: CyberGazeDoF_depthspike.log next to the DLL.
#include <RED4ext/RED4ext.hpp>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <MinHook.h>
#include <algorithm>
#include <atomic>
#include <cstdarg>
#include <cstdio>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace
{
struct Info
{
    UINT64 w = 0; UINT h = 0; DXGI_FORMAT fmt = DXGI_FORMAT_UNKNOWN;
    unsigned long long draws = 0, totalDraws = 0, lastTotal = 0;
    D3D12_RESOURCE_STATES state = D3D12_RESOURCE_STATE_COMMON; bool hasState = false;
};

std::mutex g_lock;
FILE* g_log = nullptr;
std::unordered_map<ID3D12Resource*, Info> g_info;
std::unordered_map<SIZE_T, ID3D12Resource*> g_dsv; // DSV descriptor handle -> resource
unsigned long long g_unknownBinds = 0, g_totalBinds = 0;
UINT g_dsvInc = 0;
std::atomic<bool> g_run{false};
std::thread g_thread;
thread_local std::unordered_map<void*, ID3D12Resource*> tl_depth; // command list -> bound depth texture

using CreateDsvFn = void(STDMETHODCALLTYPE*)(ID3D12Device*, ID3D12Resource*, const D3D12_DEPTH_STENCIL_VIEW_DESC*, D3D12_CPU_DESCRIPTOR_HANDLE);
using CopySimpleFn = void(STDMETHODCALLTYPE*)(ID3D12Device*, UINT, D3D12_CPU_DESCRIPTOR_HANDLE, D3D12_CPU_DESCRIPTOR_HANDLE, D3D12_DESCRIPTOR_HEAP_TYPE);
using CopyFn = void(STDMETHODCALLTYPE*)(ID3D12Device*, UINT, const D3D12_CPU_DESCRIPTOR_HANDLE*, const UINT*, UINT, const D3D12_CPU_DESCRIPTOR_HANDLE*, const UINT*, D3D12_DESCRIPTOR_HEAP_TYPE);
using OmFn = void(STDMETHODCALLTYPE*)(ID3D12GraphicsCommandList*, UINT, const D3D12_CPU_DESCRIPTOR_HANDLE*, BOOL, const D3D12_CPU_DESCRIPTOR_HANDLE*);
using DrawFn = void(STDMETHODCALLTYPE*)(ID3D12GraphicsCommandList*, UINT, UINT, UINT, UINT);
using DrawIdxFn = void(STDMETHODCALLTYPE*)(ID3D12GraphicsCommandList*, UINT, UINT, UINT, INT, UINT);
using BarrierFn = void(STDMETHODCALLTYPE*)(ID3D12GraphicsCommandList*, UINT, const D3D12_RESOURCE_BARRIER*);
using ExecFn = void(STDMETHODCALLTYPE*)(ID3D12CommandQueue*, UINT, ID3D12CommandList* const*);
using PresentFn = HRESULT(STDMETHODCALLTYPE*)(IDXGISwapChain*, UINT, UINT);
using Present1Fn = HRESULT(STDMETHODCALLTYPE*)(IDXGISwapChain*, UINT, UINT, const DXGI_PRESENT_PARAMETERS*);
ExecFn oExec; PresentFn oPresent; Present1Fn oPresent1;
CreateDsvFn oCreateDsv; CopySimpleFn oCopySimple; CopyFn oCopy; OmFn oOm; DrawFn oDraw; DrawIdxFn oDrawIdx; BarrierFn oBarrier;

void Log(const char* fmt, ...)
{
    if (!g_log) return;
    SYSTEMTIME t; GetLocalTime(&t);
    fprintf(g_log, "%02d:%02d:%02d.%03d ", t.wHour, t.wMinute, t.wSecond, t.wMilliseconds);
    va_list a; va_start(a, fmt); vfprintf(g_log, fmt, a); va_end(a);
    fputc('\n', g_log); fflush(g_log);
}

void STDMETHODCALLTYPE HCreateDsv(ID3D12Device* self, ID3D12Resource* res, const D3D12_DEPTH_STENCIL_VIEW_DESC* desc, D3D12_CPU_DESCRIPTOR_HANDLE h)
{
    try
    {
        std::lock_guard<std::mutex> g(g_lock);
        if (res)
        {
            g_dsv[h.ptr] = res;
            if (!g_info.count(res))
            {
                D3D12_RESOURCE_DESC d = res->GetDesc();
                Info i; i.w = d.Width; i.h = d.Height; i.fmt = d.Format;
                g_info[res] = i;
            }
        }
        else g_dsv.erase(h.ptr);
    }
    catch (...) {}
    oCreateDsv(self, res, desc, h);
}

void CopyDsv(SIZE_T dst, SIZE_T src)
{
    auto it = g_dsv.find(src);
    if (it != g_dsv.end()) g_dsv[dst] = it->second; else g_dsv.erase(dst);
}

void STDMETHODCALLTYPE HCopySimple(ID3D12Device* self, UINT n, D3D12_CPU_DESCRIPTOR_HANDLE dst, D3D12_CPU_DESCRIPTOR_HANDLE src, D3D12_DESCRIPTOR_HEAP_TYPE type)
{
    if (type == D3D12_DESCRIPTOR_HEAP_TYPE_DSV && g_dsvInc)
    {
        try { std::lock_guard<std::mutex> g(g_lock); for (UINT i = 0; i < n; ++i) CopyDsv(dst.ptr + (SIZE_T)i * g_dsvInc, src.ptr + (SIZE_T)i * g_dsvInc); } catch (...) {}
    }
    oCopySimple(self, n, dst, src, type);
}

void STDMETHODCALLTYPE HCopy(ID3D12Device* self, UINT nd, const D3D12_CPU_DESCRIPTOR_HANDLE* ds, const UINT* dsz, UINT ns, const D3D12_CPU_DESCRIPTOR_HANDLE* ss, const UINT* ssz, D3D12_DESCRIPTOR_HEAP_TYPE type)
{
    if (type == D3D12_DESCRIPTOR_HEAP_TYPE_DSV && g_dsvInc)
    {
        try
        {
            std::lock_guard<std::mutex> g(g_lock);
            UINT si = 0, so = 0; // source range index and offset inside it
            for (UINT d = 0; d < nd; ++d)
            {
                UINT cnt = dsz ? dsz[d] : 1;
                for (UINT k = 0; k < cnt; ++k)
                {
                    if (si >= ns) break;
                    SIZE_T src = ss[si].ptr + (SIZE_T)so * g_dsvInc;
                    CopyDsv(ds[d].ptr + (SIZE_T)k * g_dsvInc, src);
                    UINT sc = ssz ? ssz[si] : 1;
                    if (++so >= sc) { so = 0; ++si; }
                }
            }
        }
        catch (...) {}
    }
    oCopy(self, nd, ds, dsz, ns, ss, ssz, type);
}

void STDMETHODCALLTYPE HOm(ID3D12GraphicsCommandList* l, UINT n, const D3D12_CPU_DESCRIPTOR_HANDLE* rt, BOOL single, const D3D12_CPU_DESCRIPTOR_HANDLE* ds)
{
    try
    {
        ID3D12Resource* res = nullptr;
        if (ds)
        {
            std::lock_guard<std::mutex> g(g_lock);
            ++g_totalBinds;
            auto it = g_dsv.find(ds->ptr);
            if (it != g_dsv.end()) res = it->second; else ++g_unknownBinds;
        }
        tl_depth[l] = res;
    }
    catch (...) {}
    oOm(l, n, rt, single, ds);
}

void CountDraw(ID3D12GraphicsCommandList* l)
{
    try
    {
        auto it = tl_depth.find(l);
        if (it == tl_depth.end() || !it->second) return;
        std::lock_guard<std::mutex> g(g_lock);
        auto f = g_info.find(it->second);
        if (f != g_info.end()) { ++f->second.draws; ++f->second.totalDraws; }
    }
    catch (...) {}
}
void STDMETHODCALLTYPE HDraw(ID3D12GraphicsCommandList* l, UINT a, UINT b, UINT c, UINT d) { CountDraw(l); oDraw(l, a, b, c, d); }
void STDMETHODCALLTYPE HDrawIdx(ID3D12GraphicsCommandList* l, UINT a, UINT b, UINT c, INT d, UINT e) { CountDraw(l); oDrawIdx(l, a, b, c, d, e); }

void STDMETHODCALLTYPE HBarrier(ID3D12GraphicsCommandList* l, UINT n, const D3D12_RESOURCE_BARRIER* b)
{
    try
    {
        std::lock_guard<std::mutex> g(g_lock);
        for (UINT i = 0; i < n; ++i)
            if (b[i].Type == D3D12_RESOURCE_BARRIER_TYPE_TRANSITION && !(b[i].Flags & D3D12_RESOURCE_BARRIER_FLAG_BEGIN_ONLY))
            {
                auto f = g_info.find(b[i].Transition.pResource);
                if (f != g_info.end()) { f->second.state = b[i].Transition.StateAfter; f->second.hasState = true; }
            }
    }
    catch (...) {}
    oBarrier(l, n, b);
}

bool Hook(const char* name, void* target, void* detour, void** orig);
// ---- Step 2b: depth readback at Present -------------------------------------------------------------------------
std::mutex g_qLock;
std::unordered_map<ID3D12CommandQueue*, unsigned long long> g_queues; // direct queues seen in ExecuteCommandLists
thread_local bool tl_inPresent = false;

struct Rb
{
    bool dead = false, pending = false;
    ID3D12Device* dev = nullptr;
    ID3D12CommandAllocator* alloc = nullptr;
    ID3D12GraphicsCommandList* list = nullptr;
    ID3D12Fence* fence = nullptr;
    UINT64 fenceVal = 0;
    ID3D12Resource* buf = nullptr; UINT64 bufSize = 0;
    ID3D12Resource* src = nullptr; // referenced while a copy is pending
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp{};
    UINT texelBytes = 4; UINT w = 0, h = 0; D3D12_RESOURCE_STATES stateUsed = D3D12_RESOURCE_STATE_COMMON;
    unsigned long long frame = 0, pendingSince = 0, lastLog = 0, reads = 0;
    ID3D12Resource* lastChosen = nullptr;
};
Rb g_rb;
const unsigned kEveryNFrames = 3;

void Kill(const char* why)
{
    g_rb.dead = true;
    Log("READBACK DISABLED: %s", why);
}

ID3D12CommandQueue* PickQueue()
{
    std::lock_guard<std::mutex> g(g_qLock);
    ID3D12CommandQueue* best = nullptr; unsigned long long n = 0;
    for (auto& kv : g_queues) if (kv.second > n) { n = kv.second; best = kv.first; }
    return best;
}

ID3D12Resource* PickDepth()
{
    std::lock_guard<std::mutex> g(g_lock);
    ID3D12Resource* best = nullptr; unsigned long long bestDelta = 0;
    for (auto& kv : g_info)
    {
        Info& i = kv.second;
        unsigned long long delta = i.totalDraws - i.lastTotal;
        i.lastTotal = i.totalDraws;
        if (i.w >= 1000 && i.h >= 700 && (i.fmt == DXGI_FORMAT_R32G8X24_TYPELESS || i.fmt == DXGI_FORMAT_R32_TYPELESS) && delta > bestDelta)
            { bestDelta = delta; best = kv.first; }
    }
    return best ? best : g_rb.lastChosen;
}

bool EnsureObjects(ID3D12Resource* res)
{
    if (!g_rb.dev)
    {
        if (FAILED(res->GetDevice(__uuidof(ID3D12Device), (void**)&g_rb.dev))) return false;
        if (FAILED(g_rb.dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, __uuidof(ID3D12CommandAllocator), (void**)&g_rb.alloc))) return false;
        if (FAILED(g_rb.dev->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, g_rb.alloc, nullptr, __uuidof(ID3D12GraphicsCommandList), (void**)&g_rb.list))) return false;
        g_rb.list->Close();
        if (FAILED(g_rb.dev->CreateFence(0, D3D12_FENCE_FLAG_NONE, __uuidof(ID3D12Fence), (void**)&g_rb.fence))) return false;
    }
    D3D12_RESOURCE_DESC d = res->GetDesc();
    UINT rows = 0; UINT64 rowSize = 0, total = 0;
    g_rb.dev->GetCopyableFootprints(&d, 0, 1, 0, &g_rb.fp, &rows, &rowSize, &total);
    g_rb.w = (UINT)d.Width; g_rb.h = d.Height;
    g_rb.texelBytes = g_rb.w ? (UINT)(rowSize / g_rb.w) : 4;
    if (total > g_rb.bufSize)
    {
        if (g_rb.buf) { g_rb.buf->Release(); g_rb.buf = nullptr; }
        D3D12_HEAP_PROPERTIES hp{}; hp.Type = D3D12_HEAP_TYPE_READBACK;
        D3D12_RESOURCE_DESC bd{}; bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER; bd.Width = total; bd.Height = 1; bd.DepthOrArraySize = 1;
        bd.MipLevels = 1; bd.SampleDesc.Count = 1; bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
        if (FAILED(g_rb.dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &bd, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, __uuidof(ID3D12Resource), (void**)&g_rb.buf))) return false;
        g_rb.bufSize = total;
    }
    return true;
}

void ReadResult()
{
    D3D12_RANGE rr{ 0, (SIZE_T)g_rb.bufSize };
    unsigned char* p = nullptr;
    if (FAILED(g_rb.buf->Map(0, &rr, (void**)&p)) || !p) { Kill("Map failed"); return; }
    const UINT pitch = g_rb.fp.Footprint.RowPitch;
    auto at = [&](double fx, double fy) {
        UINT x = (UINT)(fx * (g_rb.w - 1)), y = (UINT)(fy * (g_rb.h - 1));
        return *reinterpret_cast<const float*>(p + (size_t)y * pitch + (size_t)x * g_rb.texelBytes);
    };
    ++g_rb.reads;
    ULONGLONG now = GetTickCount64();
    if (now - g_rb.lastLog >= 1000)
    {
        g_rb.lastLog = now;
        Log("depth raw  centre=%.6f left=%.6f right=%.6f up=%.6f down=%.6f weaponZone(.66,.78)=%.6f corner(.9,.9)=%.6f  [res %p %ux%u texel=%uB state=0x%x reads=%llu]",
            at(0.5, 0.5), at(0.25, 0.5), at(0.75, 0.5), at(0.5, 0.25), at(0.5, 0.75), at(0.66, 0.78), at(0.9, 0.9),
            (void*)g_rb.lastChosen, g_rb.w, g_rb.h, g_rb.texelBytes, (unsigned)g_rb.stateUsed, g_rb.reads);
    }
    D3D12_RANGE wr{ 0, 0 };
    g_rb.buf->Unmap(0, &wr);
}

void OnPresent()
{
    Rb& r = g_rb;
    if (r.dead) return;
    ++r.frame;
    try
    {
        if (r.dev && r.dev->GetDeviceRemovedReason() != S_OK) { Kill("device removed"); return; }
        if (r.pending)
        {
            if (r.fence->GetCompletedValue() >= r.fenceVal)
            {
                r.pending = false;
                ReadResult();
                if (r.src) { r.src->Release(); r.src = nullptr; }
            }
            else if (r.frame - r.pendingSince > 300) { Kill("copy never completed (300 frames)"); return; }
            else return;
        }
        if (r.frame % kEveryNFrames != 0) return;
        ID3D12CommandQueue* q = PickQueue();
        ID3D12Resource* res = PickDepth();
        if (!q || !res) return;
        r.lastChosen = res;
        D3D12_RESOURCE_STATES st; bool known;
        { std::lock_guard<std::mutex> g(g_lock); Info& i = g_info[res]; st = i.state; known = i.hasState; }
        if (!known) return; // never saw a barrier for it; do not guess
        if (!EnsureObjects(res)) { Kill("could not create readback objects"); return; }
        if (FAILED(r.alloc->Reset()) || FAILED(r.list->Reset(r.alloc, nullptr))) { Kill("list reset failed"); return; }
        const bool needBarrier = !(st & D3D12_RESOURCE_STATE_COPY_SOURCE);
        D3D12_RESOURCE_BARRIER b{}; b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        b.Transition.pResource = res; b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
        b.Transition.StateBefore = st; b.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
        if (needBarrier) r.list->ResourceBarrier(1, &b);
        D3D12_TEXTURE_COPY_LOCATION dst{}; dst.pResource = r.buf; dst.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT; dst.PlacedFootprint = r.fp;
        D3D12_TEXTURE_COPY_LOCATION src{}; src.pResource = res; src.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX; src.SubresourceIndex = 0;
        r.list->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);
        if (needBarrier) { std::swap(b.Transition.StateBefore, b.Transition.StateAfter); r.list->ResourceBarrier(1, &b); }
        if (FAILED(r.list->Close())) { Kill("list close failed"); return; }
        ID3D12CommandList* lists[] = { r.list };
        q->ExecuteCommandLists(1, lists);
        ++r.fenceVal;
        if (FAILED(q->Signal(r.fence, r.fenceVal))) { Kill("signal failed"); return; }
        res->AddRef(); r.src = res; r.stateUsed = st; r.pending = true; r.pendingSince = r.frame;
    }
    catch (...) { Kill("exception"); }
}

HRESULT STDMETHODCALLTYPE HPresent(IDXGISwapChain* sc, UINT a, UINT b)
{
    if (!tl_inPresent) { tl_inPresent = true; OnPresent(); tl_inPresent = false; }
    return oPresent(sc, a, b);
}
HRESULT STDMETHODCALLTYPE HPresent1(IDXGISwapChain* sc, UINT a, UINT b, const DXGI_PRESENT_PARAMETERS* p)
{
    if (!tl_inPresent) { tl_inPresent = true; OnPresent(); tl_inPresent = false; }
    return oPresent1(sc, a, b, p);
}
void STDMETHODCALLTYPE HExec(ID3D12CommandQueue* q, UINT n, ID3D12CommandList* const* l)
{
    try
    {
        D3D12_COMMAND_QUEUE_DESC d = q->GetDesc();
        if (d.Type == D3D12_COMMAND_LIST_TYPE_DIRECT) { std::lock_guard<std::mutex> g(g_qLock); ++g_queues[q]; }
    }
    catch (...) {}
    oExec(q, n, l);
}

LRESULT CALLBACK DummyProc(HWND h, UINT m, WPARAM w, LPARAM l) { return DefWindowProcW(h, m, w, l); }

bool Hook(const char* name, void* target, void* detour, void** orig);
bool InstallPresentHooks(ID3D12Device* dev)
{
    D3D12_COMMAND_QUEUE_DESC qd{}; qd.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
    ID3D12CommandQueue* q = nullptr;
    if (FAILED(dev->CreateCommandQueue(&qd, __uuidof(ID3D12CommandQueue), (void**)&q)) || !q) { Log("dummy queue failed"); return false; }
    bool ok = Hook("ExecuteCommandLists", (*reinterpret_cast<void***>(q))[10], (void*)&HExec, (void**)&oExec);

    WNDCLASSEXW wc{ sizeof(wc) }; wc.lpfnWndProc = DummyProc; wc.hInstance = GetModuleHandleW(nullptr); wc.lpszClassName = L"CyberGazeDoFDummy";
    RegisterClassExW(&wc);
    HWND hwnd = CreateWindowExW(0, wc.lpszClassName, L"", WS_OVERLAPPED, 0, 0, 16, 16, nullptr, nullptr, wc.hInstance, nullptr);
    IDXGIFactory4* f = nullptr; IDXGISwapChain1* sc = nullptr;
    if (hwnd && SUCCEEDED(CreateDXGIFactory1(__uuidof(IDXGIFactory4), (void**)&f)))
    {
        DXGI_SWAP_CHAIN_DESC1 sd{}; sd.Width = 16; sd.Height = 16; sd.Format = DXGI_FORMAT_R8G8B8A8_UNORM; sd.SampleDesc.Count = 1;
        sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT; sd.BufferCount = 2; sd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
        f->CreateSwapChainForHwnd(q, hwnd, &sd, nullptr, nullptr, &sc);
    }
    if (sc)
    {
        void** v = *reinterpret_cast<void***>(sc);
        ok &= Hook("Present", v[8], (void*)&HPresent, (void**)&oPresent);
        ok &= Hook("Present1", v[22], (void*)&HPresent1, (void**)&oPresent1);
        sc->Release();
    }
    else { Log("dummy swap chain failed"); ok = false; }
    if (f) f->Release();
    if (hwnd) DestroyWindow(hwnd);
    UnregisterClassW(wc.lpszClassName, wc.hInstance);
    q->Release();
    return ok;
}

bool Hook(const char* name, void* target, void* detour, void** orig)
{
    MH_STATUS s = MH_CreateHook(target, detour, orig);
    if (s == MH_OK) s = MH_EnableHook(target);
    Log("hook %-22s %s (%p)", name, s == MH_OK ? "enabled" : "FAILED", target);
    return s == MH_OK;
}

bool InstallHooks()
{
    ID3D12Device* dev = nullptr;
    HRESULT hr = D3D12CreateDevice(nullptr, D3D_FEATURE_LEVEL_11_0, __uuidof(ID3D12Device), (void**)&dev);
    if (FAILED(hr) || !dev) { Log("dummy device failed hr=0x%08x", (unsigned)hr); return false; }
    g_dsvInc = dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_DSV);
    ID3D12CommandAllocator* alloc = nullptr; ID3D12GraphicsCommandList* list = nullptr;
    dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, __uuidof(ID3D12CommandAllocator), (void**)&alloc);
    if (alloc) dev->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc, nullptr, __uuidof(ID3D12GraphicsCommandList), (void**)&list);
    if (!list) { Log("dummy command list failed"); return false; }
    if (MH_Initialize() != MH_OK) { Log("MH_Initialize failed"); return false; }
    void** dv = *reinterpret_cast<void***>(dev);
    void** cv = *reinterpret_cast<void***>(list);
    bool ok = true;
    ok &= Hook("CreateDepthStencilView", dv[21], (void*)&HCreateDsv, (void**)&oCreateDsv);
    ok &= Hook("CopyDescriptors", dv[23], (void*)&HCopy, (void**)&oCopy);
    ok &= Hook("CopyDescriptorsSimple", dv[24], (void*)&HCopySimple, (void**)&oCopySimple);
    ok &= Hook("DrawInstanced", cv[12], (void*)&HDraw, (void**)&oDraw);
    ok &= Hook("DrawIndexedInstanced", cv[13], (void*)&HDrawIdx, (void**)&oDrawIdx);
    ok &= Hook("ResourceBarrier", cv[26], (void*)&HBarrier, (void**)&oBarrier);
    ok &= Hook("OMSetRenderTargets", cv[46], (void*)&HOm, (void**)&oOm);
    ok &= InstallPresentHooks(dev);
    list->Close(); list->Release(); alloc->Release(); dev->Release();
    return ok;
}

// Every 5 s: top depth textures by draw calls in that interval.
void Summary()
{
    int tick = 0;
    while (g_run)
    {
        for (int i = 0; i < 50 && g_run; ++i) Sleep(100);
        if (!g_run) break;
        try
        {
            std::lock_guard<std::mutex> g(g_lock);
            std::vector<std::pair<ID3D12Resource*, Info>> v;
            for (auto& kv : g_info) if (kv.second.draws > 0) v.push_back(kv);
            std::sort(v.begin(), v.end(), [](auto& a, auto& b) { return a.second.draws > b.second.draws; });
            Log("--- summary %d: %zu depth textures drawn into, binds %llu (unknown handle %llu) ---", ++tick, v.size(), g_totalBinds, g_unknownBinds);
            for (size_t i = 0; i < v.size() && i < 8; ++i)
                Log("  %p %llux%u fmt=%u draws=%llu state=%s0x%x", (void*)v[i].first, (unsigned long long)v[i].second.w, v[i].second.h,
                    (unsigned)v[i].second.fmt, v[i].second.draws, v[i].second.hasState ? "" : "(unknown)", (unsigned)v[i].second.state);
            for (auto& kv : g_info) kv.second.draws = 0;
        }
        catch (...) {}
    }
}

void OpenLog()
{
    HMODULE self = nullptr;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, reinterpret_cast<LPCWSTR>(&OpenLog), &self);
    wchar_t path[MAX_PATH];
    GetModuleFileNameW(self, path, MAX_PATH);
    std::wstring p(path);
    p = p.substr(0, p.find_last_of(L'\\') + 1) + L"CyberGazeDoF_depthspike.log";
    _wfopen_s(&g_log, p.c_str(), L"w");
}
} // namespace

RED4EXT_C_EXPORT bool RED4EXT_CALL Main(RED4ext::v1::PluginHandle, RED4ext::v1::EMainReason aReason, const RED4ext::v1::Sdk*)
{
    if (aReason == RED4ext::v1::EMainReason::Load)
    {
        OpenLog();
        Log("CyberGazeDoF depth spike 2b loaded");
        InstallHooks();
        g_run = true;
        g_thread = std::thread(Summary);
    }
    else if (aReason == RED4ext::v1::EMainReason::Unload)
    {
        g_run = false;
        if (g_thread.joinable()) g_thread.join();
        MH_DisableHook(MH_ALL_HOOKS);
        MH_Uninitialize();
        Log("unload");
        if (g_log) fclose(g_log);
        g_log = nullptr;
    }
    return true;
}

RED4EXT_C_EXPORT void RED4EXT_CALL Query(RED4ext::v1::PluginInfo* aInfo)
{
    aInfo->name = L"CyberGazeDoF.DepthSpike";
    aInfo->author = L"CyberGazeDoF";
    aInfo->version = RED4EXT_V1_SEMVER(0, 3, 0);
    aInfo->runtime = RED4EXT_V1_RUNTIME_VERSION_INDEPENDENT;
    aInfo->sdk = RED4EXT_V1_SDK_VERSION_CURRENT;
}

RED4EXT_C_EXPORT uint32_t RED4EXT_CALL Supports() { return RED4EXT_API_VERSION_1; }
