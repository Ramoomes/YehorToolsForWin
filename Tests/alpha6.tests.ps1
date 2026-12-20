#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
foreach ($module in 'Platform','Adapters','Startup','Engine','Catalog','Diagnostics','Console','Reports','Wizard') {
    . (Join-Path $root "Setup/$module.ps1")
}
. (Join-Path $root 'Catalog/Applications.ps1')
$script:checks = 0
function Assert-A6($Condition, [string]$Name) {
    if (-not $Condition) { throw "FAILED: $Name" }
    $script:checks++
    Write-Output "ok $script:checks - $Name"
}
$catalog = @(Read-YtfAppCatalog (Join-Path $root 'Catalog/apps.json'))
$rules = @{}
Get-YtfRules | ForEach-Object { $rules[$_.Id] = $_ }
Assert-A6 ($rules.Count -eq 40 -and @($rules.Values | Where-Object Introduced -eq 'Alpha6').Count -eq 7) '40 reversible rules of which seven are new'
Assert-A6 ($rules['ui-menu-animation'].Query -eq 0x1002 -and $rules['ui-menu-animation'].Set -eq 0x1003 -and
    $rules['ui-combo-animation'].Query -eq 0x1004 -and $rules['ui-combo-animation'].Set -eq 0x1005 -and
    $rules['ui-list-smooth-scroll'].Query -eq 0x1006 -and $rules['ui-list-smooth-scroll'].Set -eq 0x1007) 'Win32 action pairs match Microsoft contracts'
Assert-A6 ($rules['edge-energy-saver'].Key -ceq 'SOFTWARE\Policies\Microsoft\Edge' -and
    $rules['edge-energy-saver'].ValueName -ceq 'BatterySaverModeAvailability' -and $rules['edge-energy-saver'].Target -eq 1 -and
    $rules['edge-energy-saver'].MinVersion -eq 160) 'new Edge policy uses exact published name and version'
Assert-A6 ($rules['windows-consumer-experiences'].Key -ceq 'SOFTWARE\Policies\Microsoft\Windows\CloudContent' -and
    $rules['windows-consumer-experiences'].PolicyFile -ceq 'CloudContent.admx' -and 'Professional' -notin $rules['windows-consumer-experiences'].Editions) 'consumer policy is edition-gated'
Assert-A6 ($rules['power-balanced-ac'].StartingValue -ceq 'a1841308-3541-4fab-bc81-f71556f20b4a' -and
    $rules['power-balanced-ac'].Target -ceq '381b4222-f694-41f0-9685-ff5bb260df2e' -and
    $rules['power-balanced-ac'].Resource -eq $rules['power-balanced'].Resource) 'AC switching uses standard power GUIDs and shared conflict identity'
Assert-A6 ((Get-YtfPurposeHint @('vlc','explorer')).Purpose -eq 'Media' -and
    (Get-YtfPurposeHint @('vlc','steam')).Confidence -eq 'mixed') 'purpose hints stay unknown for mixed workloads'
Assert-A6 ((Get-YtfGraphicsEvidence @([pscustomobject]@{ Name = 'Microsoft Basic Display Adapter' })) -eq 'basic-display-driver-detected') 'generic graphics has explicit evidence'
$findings = @(Get-YtfHealthFindings ([pscustomobject]@{ WindowsUpdate = $true }) @() '' 'General' $null)
$weak = @(Get-YtfHealthFindings ([pscustomobject]@{ PendingFileOperations = $true }) @() '' 'General' $null)
Assert-A6 ('servicing-restart' -in $findings.Id -and 'pending-file-operations' -in $weak.Id) 'WUA restart and pending file moves are separately classified'
$deep = @(Get-YtfExtendedHealthFindings @([pscustomobject]@{ ConfigManagerErrorCode = 28 }) @([pscustomobject]@{ Id = 153 }) (
    [pscustomobject]@{ State = (ConvertFrom-YtfDismHealth 'The component store is repairable.' 0) }) ([pscustomobject]@{ InstallerBusy = $true }))
Assert-A6 ($deep.Count -eq 4 -and 'update-installing' -in $deep.Id -and 'component-store-flag' -in $deep.Id -and
    (ConvertFrom-YtfDismHealth 'No component store corruption detected.' 1) -eq 'unknown') 'extended findings distinguish WUA, driver, storage and DISM errors'
$delta = Compare-YtfMetrics @{ PageFileUsedMiB = 512; SystemFreeBytes = 1024 } @{ PageFileUsedMiB = 256; SystemFreeBytes = 2048 }
Assert-A6 ($delta.PageFileUsedMiB.Delta -eq -256 -and $delta.SystemFreeBytes.Delta -eq 1024 -and $delta.CpuPercent.Evidence -eq 'unavailable') 'pagefile and free-space differences retain unknown samples'
Assert-A6 ($catalog.Count -eq 8 -and @($catalog | Where-Object { $_.variants.x86.bytes -gt 0 -and $_.variants.x64.bytes -gt 0 }).Count -eq 8) 'eight downloadable packages have pins for both architectures'
Assert-A6 (-not (Test-YtfAppPath '../outside.exe') -and -not (Test-YtfAppPath 'c:\outside.exe') -and
    -not (Test-YtfAppPath 'device/CON.exe') -and -not (Test-YtfAppUri 'https://someone:secret@mirror.test/pkg')) 'catalog rejects unsafe paths and credential URLs'
$platform = [pscustomobject]@{ Supported = $true; Architecture = 'x64'; Build = 19045; IsAdmin = $false }
$owner = '12345678-1234-1234-1234-123456789abc/S-1-5-21-1060'
$rev = 'c' * 40
$temp = Join-Path ([IO.Path]::GetTempPath()) ('ytf-alpha6-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($temp)
try {
    $library = Join-Path $temp 'Library'
    $plan = @(Get-YtfApplicationPlan $catalog $library $platform 'Legacy' 'Media')
    Assert-A6 (($plan | Where-Object { $_.App.id -eq 'vlc' }).Recommended -and
        ($plan | Where-Object { $_.App.id -eq 'firefox-esr' }).Status -eq 'requires-admin' -and
        -not ($plan | Where-Object { $_.App.id -eq 'libreoffice' }).Recommended) 'Legacy Media suggests VLC and explains elevation'
    $app = @($catalog | Where-Object id -eq 'vlc')[0]
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $valid = Join-Path $temp 'valid.zip'
    $bad = Join-Path $temp 'invalid.zip'
    foreach ($spec in @(@{ File = $valid; Entry = 'vlc-3.0.24/vlc.exe' }, @{ File = $bad; Entry = '../outside.exe' })) {
        $zip = [IO.Compression.ZipFile]::Open($spec.File, 'Create')
        try {
            $entry = $zip.CreateEntry($spec.Entry)
            $stream = $entry.Open()
            try { $stream.WriteByte(20) } finally { $stream.Dispose() }
        } finally { $zip.Dispose() }
    }
    $unpacked = Join-Path $temp 'unpacked'
    Expand-YtfPackage $valid $unpacked
    Assert-A6 ([bool](Find-YtfAppExecutable $unpacked $app.variants.x64.exe)) 'verified relative path resolves nested ZIP layouts'
    $refused = $false
    try { Expand-YtfPackage $bad (Join-Path $temp 'unsafe') } catch { $refused = $_.Exception.Message -like '*unsafe-archive-entry*' }
    Assert-A6 ($refused -and -not (Test-Path -LiteralPath (Join-Path $temp 'outside.exe'))) 'invalid ZIP is refused without extracting'
    $unsafeNetwork = $false
    try { Get-YtfPackage 'http://localhost/fixture.zip' (Join-Path $temp 'network.zip') 2 }
    catch { $unsafeNetwork = $_.Exception.Message -like '*unsafe-redirect*' }
    Assert-A6 ($unsafeNetwork -and -not (Test-Path -LiteralPath (Join-Path $temp 'network.zip'))) 'package transfer rejects HTTP before opening a file'
    $trace = @{ Downloads = 0; Installations = 0; Measures = 0; Retries = 0 }
    $patchDownload = {
        param($Uri,$Path,$Bytes)
        $trace.Downloads++
        [IO.File]::Copy($valid,$Path)
    }.GetNewClosure()
    Set-Item -Path Function:Get-YtfPackage -Value $patchDownload
    $asset = $app.variants.x64
    $asset.bytes = (Get-Item -LiteralPath $valid).Length
    $failed = Install-YtfApplication $app $library $platform
    Assert-A6 ($failed.Code -eq 'hash-failed' -and -not (Find-YtfApplication $app $library x64)) 'invalid hash never reaches extraction'
    $asset.sha256 = (Get-FileHash -LiteralPath $valid -Algorithm SHA256).Hash.ToLowerInvariant()
    $installed = Install-YtfApplication $app $library $platform
    $second = Install-YtfApplication $app $library $platform
    Assert-A6 ($installed.Status -eq 'ok' -and $second.Code -eq 'already-present' -and $trace.Downloads -eq 2) 'portable fixture installs once and detects reruns'
    $setup = Join-Path $temp 'Setup'
    [void][IO.Directory]::CreateDirectory($setup)
    $active = Join-Path $temp 'wizard-active.json'
    $state = @{ Value = [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = 'DWord'; Value = 1 }; Writes = 0 }
    $adapter = @{
        Read = { param($Rule,$Context) $state.Value }.GetNewClosure()
        Write = { param($Rule,$Snapshot,$Context) $state.Writes++; $state.Value = [pscustomobject]@{ KeyExists = $true; Exists = $Snapshot.Exists; Kind = $Snapshot.Kind; Value = $Snapshot.Value } }.GetNewClosure()
    }
    $ready = [pscustomobject]@{ Rule = $rules['transparency']; Current = $state.Value; Status = 'ready'; Relevant = $true }
    $context = @{
        Plan = { param($run) $ready }.GetNewClosure()
        Detect = { param($package,$run) 'confirmed-location' }
        Retry = { param($package) $trace.Retries++; $false }.GetNewClosure()
        Install = { param($package,$run) $trace.Installations++; [pscustomobject]@{ Status = 'ok'; Code = 'verified-path' } }.GetNewClosure()
        Measure = { param($run) $trace.Measures++; [pscustomobject]@{ SystemFreeBytes = 1500 } }.GetNewClosure()
    }
    $session = New-YtfWizardSession $platform $owner $rev 'Lightweight' 'Media' $library @($ready) @($app) @{ SystemFreeBytes = 2000 }
    Save-YtfWizard $active $session
    $session = Read-YtfWizard $active $platform $owner $rev
    $report = Resume-YtfWizard $session $active $setup $platform $adapter @($app) $context
    Assert-A6 ($report.Operations[0].Status -eq 'applied' -and $state.Writes -eq 1 -and
        $trace.Installations -eq 1 -and $report.Metrics.SystemFreeBytes.Delta -eq -500 -and
        $report.Details.Applications[0].Status -eq 'ok') 'wizard applies, installs, measures and saves one combined report'
    $loaded = Read-YtfWizard $active $platform $owner $rev
    $again = Resume-YtfWizard $loaded $active $setup $platform $adapter @($app) $context
    Assert-A6 ($loaded.Phase -eq 'Complete' -and -not $again -and $trace.Installations -eq 1 -and $trace.Measures -eq 1) 'completed wizard has no repeated side effects'
    $loaded.Phase = 'Measuring'
    $unchanged = Resume-YtfWizard $loaded $active $setup $platform $adapter @($app) $context
    Assert-A6 ($unchanged.Id -eq $report.Id -and $trace.Measures -eq 1) 'a committed report is reused if the final journal write was interrupted'
    Remove-Item -LiteralPath (Join-Path $setup "result-$($report.Id).json")
    $loaded.Phase = 'Optimizing'
    $loaded.Apps[0].Status = 'running'
    Save-YtfWizard $active $loaded
    $resume = Resume-YtfWizard $loaded $active $setup $platform $adapter @($app) $context
    Assert-A6 ($resume.Id -eq $report.Id -and $state.Writes -eq 1 -and $trace.Installations -eq 1 -and
        $resume.Details.Applications[0].Code -eq 'found-after-interruption') 'interruption resumes from existing transaction and detected executable'
    $context.Detect = { param($package,$run) }
    Remove-Item -LiteralPath (Join-Path $setup "result-$($report.Id).json")
    $loaded.Phase = 'Installing'
    $loaded.Apps[0].Status = 'running'
    $declined = Resume-YtfWizard $loaded $active $setup $platform $adapter @($app) $context
    Assert-A6 ($declined.Details.Applications[0].Code -eq 'retry-declined' -and $trace.Installations -eq 1 -and $trace.Retries -eq 1) 'missing interrupted install requires additional approval'
    $stale = New-YtfWizardSession $platform $owner $rev 'Lightweight' 'General' $library @($ready) @() @{}
    Save-YtfWizard $active $stale
    $stale = Read-YtfWizard $active $platform $owner $rev
    $ready.Current = [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = 'DWord'; Value = 2 }
    $staleResult = Resume-YtfWizard $stale $active $setup $platform $adapter @() $context
    Assert-A6 ($staleResult.Operations[0].Code -eq 'changed-since-preview' -and $state.Writes -eq 1) 'changed snapshot is skipped after resuming'
    $fakeRecovery = Join-Path $setup 'recovery.json'
    $unknownReport = Join-Path $setup 'result-readme.json'
    Set-Content -LiteralPath $unknownReport '{}'
    Assert-A6 (@(Get-YtfLocalReports $setup).Count -eq 2 -and (Test-Path -LiteralPath $fakeRecovery)) 'report browsing only selects bounded generated report files'
    $payload = ConvertTo-YtfReportEnvelope $report
    Assert-A6 ($payload.version -eq '0.1.0-rc.1' -and -not $payload.Contains('Details') -and
        -not (($payload | ConvertTo-Json -Depth 10) -match 'SystemFreeBytes|vlc|SessionId')) 'wizard metrics and package history stay local'
    $wrongOwner = $false
    try { Read-YtfWizard $active $platform ($owner + '1') $rev } catch { $wrongOwner = $true }
    Assert-A6 $wrongOwner 'wizard state refuses another owner'
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output "Alpha 6: $script:checks checks passed"
