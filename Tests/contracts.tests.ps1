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

$newPaths = [ordered]@{
    'edge-sleeping-tabs' = @('SOFTWARE\Policies\Microsoft\Edge','SleepingTabsEnabled','DWord',1)
    'edge-sleeping-tabs-5m' = @('SOFTWARE\Policies\Microsoft\Edge','SleepingTabsTimeout','DWord',300)
    'chrome-memory-saver' = @('SOFTWARE\Policies\Google\Chrome','HighEfficiencyModeEnabled','DWord',1)
    'delivery-background-cap' = @('SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization','DOPercentageMaxBackgroundBandwidth','DWord',30)
    'windows-tips' = @('SOFTWARE\Policies\Microsoft\Windows\CloudContent','DisableSoftLanding','DWord',1)
    'store-news-weather-background' = @('SOFTWARE\Policies\Microsoft\Windows\AppPrivacy','LetAppsRunInBackground_ForceDenyTheseApps','MultiString')
    'startup-onedrive' = @('Software\Microsoft\Windows\CurrentVersion\Run','OneDrive','StartupCommand')
    'startup-epic' = @('Software\Microsoft\Windows\CurrentVersion\Run','EpicGamesLauncher','StartupCommand')
}
foreach ($id in $newPaths.Keys) {
    $r = $catalog[$id]
    $e = $newPaths[$id]
    Assert-YtfContract ($r.Key -ceq $e[0] -and $r.ValueName -ceq $e[1] -and $r.Kind -ceq $e[2] -and
        ($e.Count -eq 3 -or $r.Target -ceq $e[3])) "$id contract"
}
Assert-YtfContract (($catalog['ui-client-animation'].Query -eq 0x1042 -and $catalog['ui-client-animation'].Set -eq 0x1043)) 'SPI client-area animation ABI'
Assert-YtfContract (($catalog['ui-tooltip-animation'].Query -eq 0x1016 -and $catalog['ui-tooltip-animation'].Set -eq 0x1017)) 'SPI tooltip animation ABI'
Assert-YtfContract ((@(Get-YtfServiceArguments $catalog['search-manual-hdd'] 'Manual') -join ' ') -ceq 'config WSearch start= demand') 'Windows Search SCM demand command'
Assert-YtfContract ((@(Get-YtfServiceArguments $catalog['search-manual-hdd'] 'DelayedAuto') -join ' ') -ceq 'config WSearch start= delayed-auto') 'Windows Search SCM rollback command'
Assert-YtfContract ((@(Get-YtfServiceArguments $catalog['sysmain-manual-hdd'] 'Automatic') -join ' ') -ceq 'config SysMain start= auto') 'SysMain SCM automatic rollback command'
$guarded = $false
try { Get-YtfServiceArguments $catalog['sysmain-manual-hdd'] 'Disabled' } catch { $guarded = $true }
Assert-YtfContract $guarded 'SCM adapter does not accept arbitrary service modes'
function Invoke-YtfPowerCfg([string[]]$Arguments) {
    $script:powerInvocations.Add(($Arguments -join ' '))
    if ($Arguments[0] -eq '/list') { return '381b4222-f694-41f0-9685-ff5bb260df2e' }
}
$script:powerInvocations = [Collections.Generic.List[string]]::new()
Set-YtfAdapterState $catalog['power-balanced'] (Get-YtfTarget $catalog['power-balanced']) Registry64 $true $true
Assert-YtfContract (($script:powerInvocations -join ';') -ceq '/list;/setactive 381b4222-f694-41f0-9685-ff5bb260df2e') 'powercfg lists the scheme before changing it'
function Set-YtfRegistrySnapshot([string]$Hive, [string]$Key, [string]$Name, [string]$View, $Snapshot, [switch]$CreateKey) {
    $script:registryInvocation = [pscustomobject]@{ Hive = $Hive; Key = $Key; Name = $Name; View = $View; State = $Snapshot; Create = $CreateKey }
}
Set-YtfAdapterState $catalog['edge-sleeping-tabs'] (Get-YtfTarget $catalog['edge-sleeping-tabs']) Registry64 $true $true
Assert-YtfContract ($registryInvocation.Hive -ceq 'LocalMachine' -and $registryInvocation.View -ceq 'Registry64' -and
    $registryInvocation.Key -ceq 'SOFTWARE\Policies\Microsoft\Edge' -and $registryInvocation.State.Value -eq 1 -and
    $registryInvocation.Name -ceq 'SleepingTabsEnabled' -and $registryInvocation.Create) 'browser policy writer uses actual native registry arguments'
Set-YtfAdapterState $catalog['startup-steam'] (Get-YtfTarget $catalog['startup-steam']) Registry64 $false $false
Assert-YtfContract ($registryInvocation.Hive -ceq 'CurrentUser' -and $registryInvocation.View -ceq 'Default' -and
    $registryInvocation.Key -ceq 'Software\Microsoft\Windows\CurrentVersion\Run' -and
    -not $registryInvocation.State.Exists -and -not $registryInvocation.Create) 'startup writer removes only the exact Run value'
Assert-YtfContract ((Get-YtfStartupExecutable $catalog['startup-onedrive'] '"C:\Program Files\Microsoft OneDrive\OneDrive.exe" /background') -ceq
    'C:\Program Files\Microsoft OneDrive\OneDrive.exe') 'OneDrive background launch spelling'
Assert-YtfContract (-not (Get-YtfStartupExecutable $catalog['startup-onedrive'] '"C:\Program Files\Microsoft OneDrive\OneDrive.exe" /update')) 'OneDrive updater arguments are rejected'
$admx = Join-Path ([IO.Path]::GetTempPath()) ('ytf-admx-' + [guid]::NewGuid().ToString('N'))
try {
    $null = [IO.Directory]::CreateDirectory($admx)
    $file = Join-Path $admx 'AppPrivacy.admx'
    $sample = '<policyDefinitions><policies><policy name="LetAppsRunInBackground" class="Machine" key="SOFTWARE\Policies\Microsoft\Windows\AppPrivacy"><elements><multiText valueName="LetAppsRunInBackground_ForceDenyTheseApps"/></elements></policy></policies></policyDefinitions>'
    [IO.File]::WriteAllText($file, $sample)
    Assert-YtfContract (Get-YtfAdmxRule $catalog['store-news-weather-background'] $admx) 'local ADMX must confirm path, name, machine scope and type'
    [IO.File]::WriteAllText($file, $sample.Replace('multiText','text'))
    Assert-YtfContract (-not (Get-YtfAdmxRule $catalog['store-news-weather-background'] $admx)) 'different ADMX registry value type is rejected'
    [IO.File]::WriteAllText($file, $sample.Replace('class="Machine"','class="User"'))
    Assert-YtfContract (-not (Get-YtfAdmxRule $catalog['store-news-weather-background'] $admx)) 'different ADMX scope is rejected'
} finally { Remove-Item -LiteralPath $admx -Recurse -Force -ErrorAction SilentlyContinue }
Write-Output "Total contracts: $checks checks passed"
