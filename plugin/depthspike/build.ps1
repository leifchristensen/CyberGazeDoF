# Builds CyberGazeDoF.DepthSpike.dll with MSVC (no CMake needed). Usage: powershell -File plugin\depthspike\build.ps1 [-Deploy]
param([switch]$Deploy)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\..\.."
$sdk = "$root\third_party\RED4ext.SDK"; $mh = "$root\third_party\minhook"
$out = "$PSScriptRoot\build"; New-Item -ItemType Directory -Force $out | Out-Null
# RED4ext.SDK normally generates this with CMake.
Set-Content "$sdk\include\RED4ext\Version.hpp" "#pragma once`n#define RED4EXT_VER_MAJOR 1`n#define RED4EXT_VER_MINOR 0`n#define RED4EXT_VER_PATCH 0`n#define RED4EXT_VERSION RED4EXT_VER_MAJOR * 10000 + RED4EXT_VER_MINOR * 100 + RED4EXT_VER_PATCH`n"
$vcvars = "C:\Program Files\Microsoft Visual Studio\18\Community\VC\Auxiliary\Build\vcvars64.bat"
$mhSrc = "$mh\src\buffer.c $mh\src\hook.c $mh\src\trampoline.c $mh\src\hde\hde64.c"
$cmd = "`"$vcvars`" >nul && cl /nologo /LD /std:c++20 /EHsc /O2 /MT /DWIN32_LEAN_AND_MEAN /DNOMINMAX /I`"$sdk\include`" /I`"$mh\include`" `"$PSScriptRoot\main.cpp`" $mhSrc /Fo`"$out/`" /Fe`"$out\CyberGazeDoF.DepthSpike.dll`" /link d3d12.lib dxgi.lib user32.lib"
cmd /c $cmd
if ($LASTEXITCODE -ne 0) { throw "build failed" }
if ($Deploy) {
    $dest = "E:\SteamLibrary\steamapps\common\Cyberpunk 2077\red4ext\plugins\CyberGazeDoF"
    New-Item -ItemType Directory -Force $dest | Out-Null
    Copy-Item "$out\CyberGazeDoF.DepthSpike.dll" $dest -Force
    "Deployed to $dest"
}
