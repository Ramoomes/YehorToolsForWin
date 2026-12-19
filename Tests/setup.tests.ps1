#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
foreach ($name in @('Platform','Adapters','Engine','Catalog','Diagnostics','Console','Reports')) {
    . (Join-Path $root "Setup/$name.ps1")
}

$checks = 0
function Assert-Ytf($Condition, [string]$Message) {
    if (-not $Condition) { throw "FAILED: $Message" }
    $script:checks++
    Write-Output "ok $script:checks - $Message"
}
$parseErrors = @(
    Get-ChildItem -LiteralPath $root -Recurse -File -Filter '*.ps1' | ForEach-Object {
        $tokens = $null
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$errors)
        $errors
    }
)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
Assert-Ytf ($parseErrors.Count -eq 0) 'all PowerShell files parse'

$os = [pscustomobject]@{ BuildNumber = '19045'; Version = '10.0.19045'; ProductType = 1; Caption = 'Windows 10' }
$x64 = Resolve-YtfPlatform $os AMD64 9
$x86 = Resolve-YtfPlatform $os x86 9
Assert-Ytf ($x64.Supported -and $x64.Architecture -eq 'x64') 'simulated Windows 10 x64'
Assert-Ytf ($x86.Supported -and $x86.Architecture -eq 'x86') 'simulated Windows 10 x86'
Assert-Ytf (-not (Resolve-YtfPlatform $os ARM64 12).Supported) 'ARM64 excluded'
Assert-Ytf (-not (Resolve-YtfPlatform $os AMD64 12).Supported) 'AMD64 emulation does not qualify an ARM CPU'
Assert-Ytf ((Resolve-YtfPlatform $os x86 0).Supported) 'native x86 without AMD64 extensions can qualify'
$os.BuildNumber = '22631'
Assert-Ytf ((Resolve-YtfPlatform $os AMD64 9).Family -eq 'Windows11' -and -not (Resolve-YtfPlatform $os AMD64 9).Supported) 'Windows 11 identified and excluded'
$os.BuildNumber = '19044'
$oldBuild = Resolve-YtfPlatform $os AMD64 9
$os.ProductType = 3
Assert-Ytf (-not (Resolve-YtfPlatform $os AMD64 9).Supported) 'Windows Server excluded'

$fake = @{}
$writes = [System.Collections.Generic.List[string]]::new()
$failure = @{ Enabled = $false }
$adapter = @{
    Read = {
        param($Rule)
        if ($fake.ContainsKey($Rule.Id)) { return $fake[$Rule.Id] }
        if ($Rule.Provider -ne 'UserRegistry') { return [pscustomobject]@{ Blocked = 'missing-fixture' } }
        return [pscustomobject]@{ KeyExists = $true; Exists = $false; Value = $null; Kind = $null }
    }.GetNewClosure()
    Write = {
        param($Rule, $Snapshot)
        $writes.Add($Rule.Id)
        $fake[$Rule.Id] = [pscustomobject]@{
            KeyExists = $true; Exists = $Snapshot.Exists; Value = $Snapshot.Value; Kind = $Snapshot.Kind
        }
        if ($failure.Enabled) { throw 'simulated-interruption-after-write' }
    }.GetNewClosure()
}
$fake['game-background-recording'] = [pscustomobject]@{ KeyExists = $true; Exists = $true; Value = 1; Kind = 'DWord' }
$fake['window-animation'] = [pscustomobject]@{ KeyExists = $true; Exists = $true; Value = '1'; Kind = 'String' }
$legacy = @(New-YtfPlan $x64 Legacy Gaming $adapter)
Assert-Ytf ($legacy.Count -ge 13 -and @($legacy | Where-Object Suggested).Count -eq 3) 'Legacy proposes only reversible low-risk settings'
Assert-Ytf ($legacy[3].Status -eq 'ready' -and -not $legacy[3].Suggested) 'recording change is explicit'
Assert-Ytf (@(New-YtfPlan $x86 Lightweight General $adapter | Where-Object Suggested).Count -eq 1) 'Lightweight on synthetic x86'
Assert-Ytf (@(New-YtfPlan $x64 Standard General $adapter | Where-Object Suggested).Count -eq 0) 'Standard leaves preferences intact by default'
Assert-Ytf (@(New-YtfPlan $oldBuild Legacy Gaming $adapter | Where-Object Status -ne 'unsupported').Count -eq 0) 'older builds skip writes'
Assert-Ytf ($writes.Count -eq 0) 'preview makes no writes'

$state = Join-Path ([IO.Path]::GetTempPath()) ('ytf-test-' + [guid]::NewGuid().ToString('N'))
$owner = '12345678-1234-1234-1234-123456789abc/S-1-5-21-1002'
try {
    $selected = @($legacy | Where-Object Suggested)
    $result = @(Invoke-YtfApply $x64 $state $owner $selected $adapter)
    Assert-Ytf (@($result | Where-Object Status -eq 'applied').Count -eq 3) 'apply verifies three writes'
    Assert-Ytf ((Read-YtfJournal $state $owner).Transactions[0].Entries.Count -eq 3) 'all originals are persisted'
    Assert-Ytf (@(New-YtfPlan $x64 Legacy General $adapter | Where-Object Status -eq 'already-set').Count -eq 3) 'repeated preview detects persisted settings'
    $stale = @(Invoke-YtfApply $x64 $state $owner $selected $adapter)
    Assert-Ytf ($writes.Count -eq 3 -and @($stale | Where-Object Code -eq 'changed-since-preview').Count -eq 3) 'stale plan never rewrites'
    $restored = @(Invoke-YtfRestore $x64 $state $owner $adapter)
    Assert-Ytf ($restored.Count -eq 3 -and $restored[0].Id -eq 'taskbar-animation' -and @($restored | Where-Object Status -eq 'restored').Count -eq 3) 'restore is verified in reverse order'
    Assert-Ytf (-not $fake.transparency.Exists -and $fake['window-animation'].Value -ceq '1') 'restore removes created value and returns original string'

    $next = @(New-YtfPlan $x64 Legacy Gaming $adapter | Where-Object Suggested)
    $failure.Enabled = $true
    $failed = @(Invoke-YtfApply $x64 $state $owner $next $adapter)
    $failure.Enabled = $false
    Assert-Ytf ($failed.Count -eq 1 -and $failed[0].Status -eq 'interrupted' -and $fake.transparency.Value -eq 0) 'interruption after mutation is recorded'
    $journal = Read-YtfJournal $state $owner
    Assert-Ytf ($journal.Transactions[-1].Entries[0].Status -eq 'pending') 'interrupted write has a pending journal record'
    $blocked = $false
    try { Invoke-YtfApply $x64 $state $owner $next $adapter } catch { $blocked = $true }
    Assert-Ytf $blocked 'new apply is blocked pending recovery'
    $fake.transparency = [pscustomobject]@{ KeyExists = $true; Exists = $true; Value = 1; Kind = 'DWord' }
    $conflict = Invoke-YtfRestore $x64 $state $owner $adapter
    Assert-Ytf ($conflict.Code -eq 'external-change' -and $fake.transparency.Value -eq 1) 'rollback preserves an external change'
    $fake.transparency.Value = 0
    $resumed = Invoke-YtfRestore $x64 $state $owner $adapter
    Assert-Ytf ($resumed.Status -eq 'restored' -and -not $fake.transparency.Exists) 'rollback resumes after resolving a conflict'
    $identityFailure = $false
    try { Read-YtfJournal $state ($owner + '1') } catch { $identityFailure = $true }
    Assert-Ytf $identityFailure 'another user cannot restore this journal'

    $busy = Enter-YtfLock $state $owner
    try {
        $locked = $false
        try {
            $unexpectedLock = Enter-YtfLock $state $owner
            Exit-YtfLock $unexpectedLock
        } catch { $locked = $true }
        Assert-Ytf $locked 'journal cannot be opened by a second mutator'
    } finally { Exit-YtfLock $busy }
} finally { Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue }

$before = [pscustomobject]@{ CpuPercent = 15; UsedRamMiB = 2500; Processes = 45 }
$after = [pscustomobject]@{ CpuPercent = 10; UsedRamMiB = 2300; Processes = 44 }
$delta = Compare-YtfMetrics $before $after
Assert-Ytf ($delta.CpuPercent.Delta -eq -5 -and $delta.UsedRamMiB.Delta -eq -200) 'compare uses the measured delta'
Assert-Ytf ($null -eq $delta.DiskBytesPerSecond.Delta -and $delta.DiskBytesPerSecond.Evidence -eq 'unavailable') 'missing data is not zero'
$data = [pscustomobject]@{
    PhysicalDisks = @([pscustomobject]@{ IsSystemDisk = $true; Media = 'HDD' })
    TotalRamMiB = 4096; Metrics = [pscustomobject]@{ UsedRamMiB = 3400; CpuPercent = 76 }
    StartupAvailable = $true; Startup = @()
}
Assert-Ytf ((Get-YtfRecommendation $data).Preset -eq 'Legacy') 'HDD and combined pressure suggest Legacy'
$data.TotalRamMiB = 8192
$data.Metrics.UsedRamMiB = 2000
$data.Metrics.CpuPercent = 8
Assert-Ytf ((Get-YtfRecommendation $data).Preset -eq 'Standard') 'HDD alone does not choose Legacy'

$fake['game-background-recording'] | Add-Member -NotePropertyName Managed -NotePropertyValue $true
$managed = New-YtfPlan $x64 Legacy Gaming $adapter | Where-Object { $_.Rule.Id -eq 'game-background-recording' }
Assert-Ytf ($managed.Status -eq 'managed') 'managed Game DVR preference is never offered'
$state = Join-Path ([IO.Path]::GetTempPath()) ('ytf-report-test-' + [guid]::NewGuid().ToString('N'))
try {
    Assert-Ytf ((Get-YtfPreferences $state).Preset -eq 'Auto') 'missing preferences use the automatic preset'
    Save-YtfPreferences $state Legacy Office
    $preferences = Get-YtfPreferences $state
    Assert-Ytf ($preferences.Preset -eq 'Legacy' -and $preferences.Purpose -eq 'Office') 'preferences persist independently'
    Save-YtfPreferences $state Invalid Gaming
    $preferences = Get-YtfPreferences $state
    Assert-Ytf ($preferences.Preset -eq 'Auto' -and $preferences.Purpose -eq 'Gaming') 'invalid preference is ignored'
    $first = [pscustomobject]@{ Samples = 3; SampleIntervalMs = 1000; UsedRamMiB = 2250 }
    $second = [pscustomobject]@{ Samples = 3; SampleIntervalMs = 1000; UsedRamMiB = 2000 }
    $baselinePath = Save-YtfBaseline $state $x64 $owner $first
    Assert-Ytf (Test-Path -LiteralPath $baselinePath -PathType Leaf) 'baseline persists across runs'
    $comparison = Compare-YtfBaseline $state $x64 $owner $second
    Assert-Ytf ($comparison.Metrics.UsedRamMiB.Delta -eq -250) 'second session compares with its own baseline'
    $second.Samples = 2
    $methodRejected = $false
    try { Compare-YtfBaseline $state $x64 $owner $second } catch { $methodRejected = $true }
    Assert-Ytf $methodRejected 'baseline refuses a different sample method'

    $run = Save-YtfRun $state $x64 $before $after @([pscustomobject]@{
        Id = 'transparency'; Status = 'applied'; Code = 'verified'; PrivatePath = 'C:\private'
    }) ('a' * 40)
    $envelope = ConvertTo-YtfReportEnvelope $run | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    Assert-Ytf ($envelope.consent -eq $true -and $envelope.operations[0].id -eq 'transparency') 'report projects only known fields'
    Assert-Ytf ($null -eq $envelope.Metrics -and $null -eq $envelope.Platform -and $null -eq $envelope.operations[0].PrivatePath) 'report suppresses machine details and local paths'
    $file = Get-ChildItem -LiteralPath $state -Filter 'result-*.json' -File | Select-Object -First 1
    $export = & (Join-Path $root 'YehorSetup.ps1') -Mode Export -ReportPath $file.FullName | ConvertFrom-Json
    Assert-Ytf ($export.id -eq $run.Id) 'public command exports the projected report offline'
    $rejected = $false
    try { & (Join-Path $root 'YehorSetup.ps1') -Mode Send -ReportPath $file.FullName } catch { $rejected = $true }
    Assert-Ytf $rejected 'public command requires consent before network use'
    $rejected = $false
    try { & (Join-Path $root 'YehorSetup.ps1') -Mode Apply } catch { $rejected = $true }
    Assert-Ytf $rejected 'public apply command requires explicit approval'
} finally { Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue }
Write-Output "PowerShell: $checks checks passed"
