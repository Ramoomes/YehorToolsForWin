#requires -Version 5.1
[CmdletBinding()]
param([switch]$Extended)
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw 'This smoke test requires native Windows.' }
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'Setup/Platform.ps1')
$platform = Get-YtfPlatform
if (-not $platform.Supported -or $platform.Build -ne 19045) { throw 'This smoke test targets Windows 10 22H2.' }
$platform | Format-List | Out-Host
$platform.Version
& (Join-Path $root 'Bootstrap.ps1') -SelfTest
$setup = Join-Path $root 'YehorSetup.ps1'
$plan = @(& $setup -Mode Plan -Preset Standard)
if ($plan.Count -ne 40) { throw 'Unexpected Alpha 6 plan size.' }
if (@($plan | Where-Object Suggested).Count) { throw 'Standard should preserve system settings by default.' }
$plan | ForEach-Object { "$($_.Rule.Id): $($_.Status)" }
if ($Extended) {
    & $setup -Mode DeepDiagnose |
        Select-Object @{ Name = 'TasksRead'; Expression = { $_.ScheduledTasks.Count } },
            @{ Name = 'DisksRead'; Expression = { $_.Storage.Count } },
            @{ Name = 'Errors'; Expression = { $_.ProbeErrors.Count } } | Format-List | Out-Host
}
