#requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory = $true)][ValidateSet(32,64)][int]$ExpectedBits)
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or $PSVersionTable.PSEdition -ne 'Desktop' -or
    $PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1 -or [IntPtr]::Size * 8 -ne $ExpectedBits) {
    throw 'Wrong Windows PowerShell runtime.'
}
$root = Split-Path -Parent $PSScriptRoot
foreach ($test in @('rc1.tests.ps1','rc2.tests.ps1','setup.tests.ps1','alpha4.tests.ps1','contracts.tests.ps1','alpha5.tests.ps1','bootstrap.tests.ps1','alpha6.tests.ps1')) {
    & (Join-Path $PSScriptRoot $test)
}
& (Join-Path $root 'Bootstrap.ps1') -SelfTest

# This test writes only to a randomly named HKCU fixture and removes it afterward.
. (Join-Path $root 'Setup/Platform.ps1')
. (Join-Path $root 'Setup/Adapters.ps1')
$key = 'Software\YehorToolsForWin-CI-' + [guid]::NewGuid().ToString('N')
$base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', 'Default')
try {
    $fixture = $base.CreateSubKey($key)
    $fixture.Dispose()
    Set-YtfRegistrySnapshot CurrentUser $key 'Feature' Default ([pscustomobject]@{ Exists = $true; Kind = 'DWord'; Value = 1 })
    $state = Get-YtfRegistrySnapshot CurrentUser $key 'Feature' Default
    if (-not $state.Exists -or $state.Kind -ne 'DWord' -or $state.Value -ne 1) { throw 'Native DWORD round trip failed.' }
    $sample = @('Microsoft.BingNews_8wekyb3d8bbwe','Microsoft.BingWeather_8wekyb3d8bbwe')
    Set-YtfRegistrySnapshot CurrentUser $key 'Apps' Default ([pscustomobject]@{ Exists = $true; Kind = 'MultiString'; Value = $sample })
    $multi = Get-YtfRegistrySnapshot CurrentUser $key 'Apps' Default
    if ($multi.Kind -ne 'MultiString' -or ($multi.Value -join ',') -cne ($sample -join ',')) { throw 'Native REG_MULTI_SZ round trip failed.' }
    Set-YtfRegistrySnapshot CurrentUser $key 'Feature' Default ([pscustomobject]@{ Exists = $false })
    if ((Get-YtfRegistrySnapshot CurrentUser $key 'Feature' Default).Exists) { throw 'Native fixture rollback failed.' }
} finally {
    $base.DeleteSubKeyTree($key, $false)
    $base.Dispose()
}
"Windows PowerShell 5.1 ($ExpectedBits bit): isolated HKCU fixture and offline suites passed."
