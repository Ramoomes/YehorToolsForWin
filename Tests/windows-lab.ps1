#requires -Version 5.1
[CmdletBinding()]
param([switch]$Extended, [switch]$ComponentHealth, [switch]$UpdateHealth)
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw 'Use a Windows 10 22H2 laboratory machine.' }
$core = Join-Path (Split-Path -Parent $PSScriptRoot) 'Setup/Platform.ps1'
. $core
$platform = Get-YtfPlatform
if (-not $platform.Supported -or $platform.Build -ne 19045) { throw 'This matrix requires Windows 10 22H2.' }

$native = if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) { 'Sysnative' } else { 'System32' }
$runtimes = if ([Environment]::Is64BitOperatingSystem) {
    @(@{ Bits = 64; Folder = $native }, @{ Bits = 32; Folder = 'SysWOW64' })
} else { @(@{ Bits = 32; Folder = $native }) }
foreach ($runtime in $runtimes) {
    $exe = Join-Path $env:WINDIR "$($runtime.Folder)\WindowsPowerShell\v1.0\powershell.exe"
    if (-not [IO.File]::Exists($exe)) { throw "Missing Windows PowerShell runtime: $($runtime.Bits)" }
    & $exe -NoLogo -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'windows-ci.ps1') -ExpectedBits $runtime.Bits
    if ($LASTEXITCODE) { throw "Windows PowerShell CI failed: $LASTEXITCODE" }
    $arguments = @('-NoLogo','-NoProfile','-NonInteractive','-File',(Join-Path $PSScriptRoot 'windows-smoke.ps1'))
    if ($Extended -or $ComponentHealth -or $UpdateHealth) { $arguments += '-Extended' }
    if ($ComponentHealth) { $arguments += '-ComponentHealth' }
    if ($UpdateHealth) { $arguments += '-UpdateHealth' }
    & $exe @arguments
    if ($LASTEXITCODE) { throw "Windows smoke failed: $LASTEXITCODE" }
}
