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
std::atomic<ID3D12Resource*> g_chosen{nullptr};   // the scene depth texture we snapshot
ID3D12Resource* g_snapRes = nullptr;             // default-heap buffer holding the snapshot of its depth plane
D3D12_PLACED_SUBRESOURCE_FOOTPRINT g_snapFp{};
std::atomic<bool> g_snapReady{false};
std::atomic<float> g_reqX{0.5f}, g_reqY{0.5f};       // the screen point the script asked about (0..1, y down)
std::atomic<unsigned long long> g_lastCall{0};       // GetTickCount64 of the last script request; no work is done when idle
std::atomic<float> g_depthRaw{-1.0f};                // latest raw (reversed) depth at the requested point
std::atomic<unsigned long long> g_depthTick{0};      // when g_depthRaw was produced
inline bool Wanted() { return GetTickCount64() - g_lastCall.load() < 2000; }
std::atomic<unsigned long long> g_armAt{0}; // capture only after this frame number
UINT64 g_expW = 0; UINT g_expH = 0; DXGI_FORMAT g_expFmt = DXGI_FORMAT_UNKNOWN; ID3D12Resource* g_keep = nullptr; // keeps the chosen texture alive
std::atomic<unsigned long long> g_capCount{0}, g_frame{0}, g_capFrame{0};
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
    // Snapshot: right after the scene depth texture leaves DEPTH_WRITE (the depth pass is finished), copy its depth plane
    // into our private buffer from inside the command list the game is recording, so the data is the final scene depth
    // and cannot have been overwritten by other resources sharing the same memory.
    try
    {
        if (!g_snapReady || g_frame.load() < g_armAt.load() || !Wanted()) return;
        ID3D12Resource* want = g_chosen;
        for (UINT i = 0; i < n; ++i)
        {
            const D3D12_RESOURCE_BARRIER& x = b[i];
            if (x.Type != D3D12_RESOURCE_BARRIER_TYPE_TRANSITION || x.Transition.pResource != want) continue;
            if (x.Flags & D3D12_RESOURCE_BARRIER_FLAG_BEGIN_ONLY) continue;
            if (!(x.Transition.StateBefore & D3D12_RESOURCE_STATE_DEPTH_WRITE) || (x.Transition.StateAfter & D3D12_RESOURCE_STATE_DEPTH_WRITE)) continue;
            if (l->GetType() != D3D12_COMMAND_LIST_TYPE_DIRECT) continue;
            // The depth plane is subresource 0 and the stencil plane is subresource 1. Only act on a barrier that covers
            // the depth plane, and only ever transition plane 0, so we never assume the stencil plane's state.
            if (x.Transition.Subresource != D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES && x.Transition.Subresource != 0) continue;
            {   // the texture must still be exactly what we sized the snapshot for
                D3D12_RESOURCE_DESC dd = want->GetDesc();
                if (dd.Width != g_expW || dd.Height != g_expH || dd.Format != g_expFmt) continue;
            }
            if (g_capCount < 5) Log("capture #%llu: barrier subres=%u before=0x%x after=0x%x flags=0x%x listType=%d", (unsigned long long)g_capCount + 1,
                (unsigned)x.Transition.Subresource, (unsigned)x.Transition.StateBefore, (unsigned)x.Transition.StateAfter, (unsigned)x.Flags, (int)l->GetType());
            D3D12_RESOURCE_BARRIER t{}; t.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
            t.Transition.pResource = want; t.Transition.Subresource = 0;
            t.Transition.StateBefore = x.Transition.StateAfter; t.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
            oBarrier(l, 1, &t);
            D3D12_TEXTURE_COPY_LOCATION dst{}; dst.pResource = g_snapRes; dst.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT; dst.PlacedFootprint = g_snapFp;
            D3D12_TEXTURE_COPY_LOCATION src{}; src.pResource = want; src.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX; src.SubresourceIndex = 0;
            l->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);
            std::swap(t.Transition.StateBefore, t.Transition.StateAfter);
            oBarrier(l, 1, &t);
            ++g_capCount; g_capFrame = g_frame.load();
        }
    }
    catch (...) {}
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
    UINT64 snapSize = 0;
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
        // Small readback buffer for the sample points.
        D3D12_HEAP_PROPERTIES hp{}; hp.Type = D3D12_HEAP_TYPE_READBACK;
        D3D12_RESOURCE_DESC bd{}; bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER; bd.Width = 4096; bd.Height = 1; bd.DepthOrArraySize = 1;
        bd.MipLevels = 1; bd.SampleDesc.Count = 1; bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
        if (FAILED(g_rb.dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &bd, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, __uuidof(ID3D12Resource), (void**)&g_rb.buf))) return false;
        g_rb.bufSize = 4096;
    }
    D3D12_RESOURCE_DESC d = res->GetDesc();
    UINT rows = 0; UINT64 rowSize = 0, total = 0;
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp{};
    g_rb.dev->GetCopyableFootprints(&d, 0, 1, 0, &fp, &rows, &rowSize, &total);
    g_rb.w = (UINT)d.Width; g_rb.h = d.Height;
    g_rb.texelBytes = g_rb.w ? (UINT)(rowSize / g_rb.w) : 4;
    if (total > g_rb.snapSize || res != g_rb.lastChosen)
    {
        // A private copy of the depth plane in a default-heap buffer (not aliased with anything else). The game's own
        // command list fills it at the moment the depth pass ends; see HBarrier.
        g_snapReady = false;
        if (total > g_rb.snapSize)
        {
            if (g_snapRes) { g_snapRes->Release(); g_snapRes = nullptr; }
            D3D12_HEAP_PROPERTIES hp{}; hp.Type = D3D12_HEAP_TYPE_DEFAULT;
            D3D12_RESOURCE_DESC bd{}; bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER; bd.Width = total; bd.Height = 1; bd.DepthOrArraySize = 1;
            bd.MipLevels = 1; bd.SampleDesc.Count = 1; bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
            if (FAILED(g_rb.dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &bd, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, __uuidof(ID3D12Resource), (void**)&g_snapRes))) return false;
            g_rb.snapSize = total;
        }
        g_snapFp = fp;
        res->AddRef();
        if (g_keep) g_keep->Release();
        g_keep = res;
        g_expW = d.Width; g_expH = d.Height; g_expFmt = d.Format;
        g_chosen = res;
        g_armAt = g_frame.load() + 150; // wait about 150 frames before capturing, so loading screens are not touched
        g_snapReady = true;
        Log("snapshot target set: %p %ux%u footprint pitch=%u texel=%uB", (void*)res, g_rb.w, g_rb.h, fp.Footprint.RowPitch, g_rb.texelBytes);
    }
    return true;
}

const int kTaps = 5;
const int kTapRadius = 6; // pixels; a small cross around the requested point, the median is returned
void TapPixel(int i, UINT& x, UINT& y)
{
    static const int dx[kTaps] = { 0, -kTapRadius, kTapRadius, 0, 0 };
    static const int dy[kTaps] = { 0, 0, 0, -kTapRadius, kTapRadius };
    float fx = std::min(1.0f, std::max(0.0f, g_reqX.load())), fy = std::min(1.0f, std::max(0.0f, g_reqY.load()));
    int px = (int)(fx * (g_rb.w - 1)) + dx[i], py = (int)(fy * (g_rb.h - 1)) + dy[i];
    x = (UINT)std::min<int>((int)g_rb.w - 1, std::max(0, px));
    y = (UINT)std::min<int>((int)g_rb.h - 1, std::max(0, py));
}

void ReadResult(unsigned long long capAge)
{
    D3D12_RANGE rr{ 0, kTaps * 4 };
    float* p = nullptr;
    if (FAILED(g_rb.buf->Map(0, &rr, (void**)&p)) || !p) { Kill("Map failed"); return; }
    ++g_rb.reads;
    float v[kTaps]; for (int i = 0; i < kTaps; ++i) v[i] = p[i];
    std::sort(v, v + kTaps);
    g_depthRaw = v[kTaps / 2];
    g_depthTick = GetTickCount64();
    ULONGLONG now = GetTickCount64();
    if (now - g_rb.lastLog >= 1000)
    {
        g_rb.lastLog = now;
        Log("depth at (%.3f,%.3f): taps %.6f %.6f %.6f %.6f %.6f -> median %.6f [captures=%llu snapshot-age=%llu frames reads=%llu]",
            g_reqX.load(), g_reqY.load(), p[0], p[1], p[2], p[3], p[4], v[kTaps / 2], (unsigned long long)g_capCount, capAge, g_rb.reads);
    }
    D3D12_RANGE wr{ 0, 0 };
    g_rb.buf->Unmap(0, &wr);
}

void OnPresent()
{
    Rb& r = g_rb;
    if (r.dead) return;
    ++r.frame;
    g_frame = r.frame;
    try
    {
        if (r.dev && r.dev->GetDeviceRemovedReason() != S_OK) { Kill("device removed"); return; }
        if (r.pending)
        {
            if (r.fence->GetCompletedValue() >= r.fenceVal)
            {
                r.pending = false;
                ReadResult(r.frame - r.pendingSince);
            }
            else if (r.frame - r.pendingSince > 300) { Kill("copy never completed (300 frames)"); return; }
            else return;
        }
        if (r.frame % kEveryNFrames != 0 || !Wanted()) return;
        ID3D12CommandQueue* q = PickQueue();
        ID3D12Resource* res = PickDepth();
        if (!q || !res) return;
        if (!r.dev || res != r.lastChosen)
        {
            std::lock_guard<std::mutex> g(g_lock);
            if (!g_info[res].hasState) return;
        }
        if (!EnsureObjects(res)) { Kill("could not create readback objects"); return; }
        r.lastChosen = res;
        if (g_capCount == 0) return; // nothing captured yet
        { std::lock_guard<std::mutex> g(g_lock); r.stateUsed = g_info[res].state; }
        if (FAILED(r.alloc->Reset()) || FAILED(r.list->Reset(r.alloc, nullptr))) { Kill("list reset failed"); return; }
        D3D12_RESOURCE_BARRIER b{}; b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        b.Transition.pResource = g_snapRes; b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
        b.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_DEST; b.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
        r.list->ResourceBarrier(1, &b);
        const UINT pitch = g_snapFp.Footprint.RowPitch;
        for (int i = 0; i < kTaps; ++i)
        {
            UINT x, y; TapPixel(i, x, y);
            r.list->CopyBufferRegion(r.buf, (UINT64)i * 4, g_snapRes, (UINT64)y * pitch + (UINT64)x * r.texelBytes, 4);
        }
        std::swap(b.Transition.StateBefore, b.Transition.StateAfter);
        r.list->ResourceBarrier(1, &b);
        if (FAILED(r.list->Close())) { Kill("list close failed"); return; }
        ID3D12CommandList* lists[] = { r.list };
        q->ExecuteCommandLists(1, lists);
        ++r.fenceVal;
        if (FAILED(q->Signal(r.fence, r.fenceVal))) { Kill("signal failed"); return; }
        r.pending = true; r.pendingSince = r.frame;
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

// ---- Script-facing native: Game.CyberGazeDepthRaw(x, y) -> Float --------------------------------------------------
// Returns the raw reversed-Z depth (0 = infinitely far, larger = nearer) at a screen point (0..1, y down), or -1 when
// no fresh value exists yet. The first calls only wake the readback up; values arrive a few frames later.
void DepthRawNative(RED4ext::IScriptable*, RED4ext::CStackFrame* f, float* out, int64_t)
{
    float x = 0.5f, y = 0.5f;
    RED4ext::GetParameter(f, &x);
    RED4ext::GetParameter(f, &y);
    f->code++;
    g_reqX = x; g_reqY = y;
    g_lastCall = GetTickCount64();
    float r = -1.0f;
    if (!g_rb.dead && GetTickCount64() - g_depthTick.load() < 500) r = g_depthRaw.load();
    if (out) *out = r;
}

bool g_nativeRegistered = false;
bool OnState(RED4ext::CGameApplication*)
{
    if (g_nativeRegistered) return true;
    try
    {
        auto rtti = RED4ext::CRTTISystem::Get();
        if (!rtti) { Log("RTTI not ready, will retry"); return true; }
        auto fn = RED4ext::CGlobalFunction::Create("CyberGazeDepthRaw", "CyberGazeDepthRaw", &DepthRawNative);
        fn->flags = { .isNative = true, .isStatic = true };
        fn->AddParam("Float", "x");
        fn->AddParam("Float", "y");
        fn->SetReturnType("Float");
        rtti->RegisterFunction(fn);
        g_nativeRegistered = true;
        Log("registered native CyberGazeDepthRaw(Float, Float) -> Float");
    }
    catch (...) { Log("native registration threw"); }
    return true;
}
bool OnStateNoop(RED4ext::CGameApplication*) { return true; }
RED4ext::v1::GameState g_stateInit{ OnState, OnStateNoop, OnStateNoop };
RED4ext::v1::GameState g_stateRun{ OnState, OnStateNoop, OnStateNoop };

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

RED4EXT_C_EXPORT bool RED4EXT_CALL Main(RED4ext::v1::PluginHandle aHandle, RED4ext::v1::EMainReason aReason, const RED4ext::v1::Sdk* aSdk)
{
    if (aReason == RED4ext::v1::EMainReason::Load)
    {
        OpenLog();
        Log("CyberGazeDoF depth reader 3 loaded");
        InstallHooks();
        if (aSdk && aSdk->gameStates)
        {
            aSdk->gameStates->Add(aHandle, RED4ext::EGameStateType::Initialization, &g_stateInit);
            aSdk->gameStates->Add(aHandle, RED4ext::EGameStateType::Running, &g_stateRun);
        }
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
    aInfo->version = RED4EXT_V1_SEMVER(0, 6, 0);
    aInfo->runtime = RED4EXT_V1_RUNTIME_VERSION_INDEPENDENT;
    aInfo->sdk = RED4EXT_V1_SDK_VERSION_CURRENT;
}

RED4EXT_C_EXPORT uint32_t RED4EXT_CALL Supports() { return RED4EXT_API_VERSION_1; }
