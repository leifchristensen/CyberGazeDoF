# Copies the CET test mod into the game folder. Writes only to the CyberGazeDoF folder; backs up anything it replaces.
param([string]$Game = 'E:\SteamLibrary\steamapps\common\Cyberpunk 2077')
$ErrorActionPreference = 'Stop'
$src = Join-Path $PSScriptRoot '..\src\cet\CyberGazeDoF'
$dst = Join-Path $Game 'bin\x64\plugins\cyber_engine_tweaks\mods\CyberGazeDoF'
New-Item -ItemType Directory -Force $dst | Out-Null
$existing = Join-Path $dst 'init.lua'
if (Test-Path $existing) {
    Copy-Item $existing ($existing + '.bak_' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
}
Copy-Item (Join-Path $src '*') $dst -Recurse -Force
Write-Host "Deployed to $dst"
