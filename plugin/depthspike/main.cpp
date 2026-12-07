// CyberGazeDoF depth spike (read-only). Hooks ID3D12Device::CreateDepthStencilView and logs every distinct depth
// texture the game creates (size, format, flags), so we can see which one holds the scene depth.
// Changes no game behaviour. Log: CyberGazeDoF_depthspike.log next to this DLL.
#include <RED4ext/RED4ext.hpp>
#include <d3d12.h>
#include <MinHook.h>
#include <cstdio>
#include <mutex>
#include <string>
#include <unordered_map>

namespace
{
std::mutex g_lock;
FILE* g_log = nullptr;
std::unordered_map<ID3D12Resource*, int> g_seen; // resource -> times a DSV was created for it
using CreateDsvFn = void(STDMETHODCALLTYPE*)(ID3D12Device*, ID3D12Resource*, const D3D12_DEPTH_STENCIL_VIEW_DESC*,
                                              D3D12_CPU_DESCRIPTOR_HANDLE);
CreateDsvFn g_origCreateDsv = nullptr;

void Log(const char* fmt, ...)
{
    if (!g_log) return;
    SYSTEMTIME t; GetLocalTime(&t);
    fprintf(g_log, "%02d:%02d:%02d.%03d ", t.wHour, t.wMinute, t.wSecond, t.wMilliseconds);
    va_list a; va_start(a, fmt); vfprintf(g_log, fmt, a); va_end(a);
    fputc('\n', g_log); fflush(g_log);
}

void STDMETHODCALLTYPE HookCreateDsv(ID3D12Device* self, ID3D12Resource* res, const D3D12_DEPTH_STENCIL_VIEW_DESC* desc,
                                     D3D12_CPU_DESCRIPTOR_HANDLE h)
{
    try
    {
        if (res)
        {
            std::lock_guard<std::mutex> g(g_lock);
            int& n = g_seen[res];
            if (n++ == 0)
            {
                D3D12_RESOURCE_DESC d = res->GetDesc();
                Log("DSV new resource %p  %llux%u  array/depth=%u mips=%u  resFmt=%u viewFmt=%u dim=%d msaa=%u flags=0x%x  (distinct so far: %zu)",
                    (void*)res, (unsigned long long)d.Width, d.Height, d.DepthOrArraySize, d.MipLevels, (unsigned)d.Format,
                    desc ? (unsigned)desc->Format : 0u, (int)d.Dimension, d.SampleDesc.Count, (unsigned)d.Flags, g_seen.size());
            }
        }
    }
    catch (...) {}
    g_origCreateDsv(self, res, desc, h);
}

bool InstallHook()
{
    ID3D12Device* dev = nullptr;
    HRESULT hr = D3D12CreateDevice(nullptr, D3D_FEATURE_LEVEL_11_0, __uuidof(ID3D12Device), (void**)&dev);
    if (FAILED(hr) || !dev) { Log("dummy device failed hr=0x%08x", (unsigned)hr); return false; }
    void** vtbl = *reinterpret_cast<void***>(dev);
    void* target = vtbl[21]; // ID3D12Device::CreateDepthStencilView
    if (MH_Initialize() != MH_OK) { Log("MH_Initialize failed"); dev->Release(); return false; }
    MH_STATUS s = MH_CreateHook(target, reinterpret_cast<void*>(&HookCreateDsv), reinterpret_cast<void**>(&g_origCreateDsv));
    if (s != MH_OK) { Log("MH_CreateHook failed %d", (int)s); dev->Release(); return false; }
    s = MH_EnableHook(target);
    dev->Release();
    Log("CreateDepthStencilView hook %s (target %p)", s == MH_OK ? "enabled" : "FAILED", target);
    return s == MH_OK;
}

void OpenLog(RED4ext::v1::PluginHandle)
{
    HMODULE self = nullptr;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                       reinterpret_cast<LPCWSTR>(&OpenLog), &self);
    wchar_t path[MAX_PATH];
    GetModuleFileNameW(self, path, MAX_PATH);
    std::wstring p(path);
    p = p.substr(0, p.find_last_of(L'\\') + 1) + L"CyberGazeDoF_depthspike.log";
    _wfopen_s(&g_log, p.c_str(), L"w");
}
} // namespace

RED4EXT_C_EXPORT bool RED4EXT_CALL Main(RED4ext::v1::PluginHandle aHandle, RED4ext::v1::EMainReason aReason, const RED4ext::v1::Sdk*)
{
    if (aReason == RED4ext::v1::EMainReason::Load)
    {
        OpenLog(aHandle);
        Log("CyberGazeDoF depth spike loaded");
        InstallHook();
    }
    else if (aReason == RED4ext::v1::EMainReason::Unload)
    {
        Log("unload; %zu distinct depth resources seen", g_seen.size());
        MH_DisableHook(MH_ALL_HOOKS);
        MH_Uninitialize();
        if (g_log) fclose(g_log);
        g_log = nullptr;
    }
    return true;
}

RED4EXT_C_EXPORT void RED4EXT_CALL Query(RED4ext::v1::PluginInfo* aInfo)
{
    aInfo->name = L"CyberGazeDoF.DepthSpike";
    aInfo->author = L"CyberGazeDoF";
    aInfo->version = RED4EXT_V1_SEMVER(0, 1, 0);
    aInfo->runtime = RED4EXT_V1_RUNTIME_VERSION_INDEPENDENT;
    aInfo->sdk = RED4EXT_V1_SDK_VERSION_CURRENT;
}

RED4EXT_C_EXPORT uint32_t RED4EXT_CALL Supports() { return RED4EXT_API_VERSION_1; }
