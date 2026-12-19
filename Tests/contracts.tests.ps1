#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
foreach ($file in @('Platform','Adapters','Catalog','Engine')) { . (Join-Path $root "Setup/$file.ps1") }
$catalog = @{}
Get-YtfRules | ForEach-Object { $catalog[$_.Id] = $_ }
$checks = 0
function Assert-YtfContract($Condition, [string]$Name) {
    if (-not $Condition) { throw "Contract failed: $Name" }
    $script:checks++
    Write-Output "ok $script:checks - $Name"
}
$expect = [ordered]@{
    'edge-startup-boost' = @('SOFTWARE\Policies\Microsoft\Edge', 'StartupBoostEnabled', 'DWord', 0)
    'edge-background' = @('SOFTWARE\Policies\Microsoft\Edge', 'BackgroundModeEnabled', 'DWord', 0)
    'chrome-background' = @('SOFTWARE\Policies\Google\Chrome', 'BackgroundModeEnabled', 'DWord', 0)
    'delivery-no-peers' = @('SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization', 'DODownloadMode', 'DWord', 0)
    'startup-steam' = @('Software\Microsoft\Windows\CurrentVersion\Run', 'Steam', 'StartupCommand', $null)
    'startup-spotify' = @('Software\Microsoft\Windows\CurrentVersion\Run', 'Spotify', 'StartupCommand', $null)
    'transparency' = @('Software\Microsoft\Windows\CurrentVersion\Themes\Personalize', 'EnableTransparency', 'DWord', 0)
    'window-animation' = @('Control Panel\Desktop\WindowMetrics', 'MinAnimate', 'String', '0')
    'taskbar-animation' = @('Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'TaskbarAnimations', 'DWord', 0)
    'game-background-recording' = @('System\GameConfigStore', 'GameDVR_Enabled', 'DWord', 0)
}
foreach ($id in $expect.Keys) {
    $r = $catalog[$id]
    $e = $expect[$id]
    Assert-YtfContract ($r.Key -ceq $e[0] -and $r.ValueName -ceq $e[1] -and $r.Kind -ceq $e[2] -and $r.Target -ceq $e[3]) "$id registry path, name, type and target"
}
Write-Output "Contracts: $checks checks passed"
