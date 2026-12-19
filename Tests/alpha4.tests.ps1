#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
foreach ($module in @('Platform','Adapters','Engine','Catalog','Diagnostics','Console','Reports')) {
    . (Join-Path $root "Setup/$module.ps1")
}
$count = 0
function Assert-Alpha4($Condition, [string]$Message) {
    if (-not $Condition) { throw "FAILED: $Message" }
    $script:count++
    Write-Output "ok $script:count - $Message"
}
function New-TestState([string]$Kind, $Value) {
    if (-not $Kind) {
        return [pscustomobject]@{ KeyExists = $true; Exists = $false; Kind = $null; Value = $null }
    }
    [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = $Kind; Value = $Value }
}

$rules = @{}
Get-YtfRules | ForEach-Object { $rules[$_.Id] = $_ }
Assert-Alpha4 ($rules.Count -ge 13) 'Alpha 4 rules remain available'
Assert-Alpha4 (@($rules.Values.Provider | Select-Object -Unique).Count -ge 5) 'catalog uses five adapter providers'
$steam = $rules['startup-steam']
$valid = '"C:\Program Files (x86)\Steam\steam.exe" -silent'
Assert-Alpha4 ((Get-YtfStartupExecutable $steam $valid) -ceq 'C:\Program Files (x86)\Steam\steam.exe') 'known command shape is recognized'
Assert-Alpha4 (-not (Get-YtfStartupExecutable $steam ('"C:\tmp\something.exe" -silent'))) 'unknown program is rejected'
Assert-Alpha4 (-not (Get-YtfStartupExecutable $steam ($valid + ' -additional'))) 'unexpected arguments are rejected'
$native = @(Get-YtfPowerIds "Схема GUID: 381B4222-F694-41F0-9685-FF5BB260DF2E (Сбалансированная)")
Assert-Alpha4 ($native.Count -eq 1 -and $native[0] -ceq $rules['power-balanced'].Target) 'power GUID parser is locale independent'
Assert-Alpha4 (@(Get-YtfPowerIds 'Unexpected output').Count -eq 0) 'unrecognized power output is not accepted'

$delayed = New-TestState 'DWord' 1
Assert-Alpha4 ((Resolve-YtfSearchMode Automatic $delayed) -eq 'DelayedAuto') 'service reader preserves delayed automatic start'
Assert-Alpha4 ((Resolve-YtfSearchMode Manual $delayed) -eq 'Manual') 'demand mode is distinct even if a delayed flag is present'
Assert-Alpha4 (-not (Resolve-YtfSearchMode Automatic (New-TestState $null $null))) 'unsupported service baseline is rejected'
$os = [pscustomobject]@{ BuildNumber = '19045'; Version = '10.0.19045'; ProductType = 1; Caption = 'Windows 10' }
$platform = Resolve-YtfPlatform $os AMD64 9
$realRead = Get-YtfAdapterState $rules['edge-background'] Registry64 $false $false
Assert-Alpha4 ($realRead.Blocked -eq 'requires-admin') 'machine adapter denies writes without elevation'
$realRead = Get-YtfAdapterState $rules['edge-background'] Registry64 $true $false
Assert-Alpha4 ($realRead.Blocked -eq 'managed-computer') 'machine adapter protects managed computers'
$policyRejected = $false
try { Set-YtfAdapterState $rules['edge-background'] (New-TestState 'DWord' 0) Registry64 $true $false } catch { $policyRejected = $true }
Assert-Alpha4 $policyRejected 'machine write independently enforces management guard'
$readOnly = Get-YtfCurrentStatus $rules['edge-background'] ([pscustomobject]@{
    KeyExists = $true; Exists = $true; Kind = 'DWord'; Value = 1; Managed = $true
}) (Get-YtfTarget $rules['edge-background'])
Assert-Alpha4 ($readOnly -eq 'managed') 'existing browser policy is not overwritten'

$map = @{
    'transparency' = New-TestState 'DWord' 1
    'window-animation' = New-TestState 'String' '1'
    'startup-steam' = New-TestState 'StartupCommand' $valid
    'edge-background' = New-TestState $null $null
    'search-manual-hdd' = New-TestState 'ServiceMode' 'DelayedAuto'
    'power-balanced' = New-TestState 'PowerScheme' $rules['power-balanced'].StartingValue
}
$map['power-saver-battery'] = $map['power-balanced']
$writes = [System.Collections.Generic.List[string]]::new()
$adapter = @{
    Read = {
        param($Rule)
        if ($map.ContainsKey($Rule.Id)) { return $map[$Rule.Id] }
        [pscustomobject]@{ Blocked = 'not-present' }
    }.GetNewClosure()
    Write = {
        param($Rule, $Snapshot)
        $writes.Add($Rule.Id)
        $previous = [pscustomobject]@{ KeyExists = $true; Exists = $Snapshot.Exists; Kind = $Snapshot.Kind; Value = $Snapshot.Value }
        if ($Rule.Provider -eq 'Power') {
            $map['power-balanced'] = $previous
            $map['power-saver-battery'] = $previous
        } else { $map[$Rule.Id] = $previous }
    }.GetNewClosure()
}
$diagnostics = [pscustomobject]@{ BackgroundApps = @([pscustomobject]@{ Name = 'msedge'; BackgroundOnly = $true }) }
$office = @(New-YtfPlan $platform Lightweight Office $adapter $diagnostics)
$gaming = @(New-YtfPlan $platform Lightweight Gaming $adapter $diagnostics)
Assert-Alpha4 (($office | Where-Object { $_.Rule.Id -eq 'startup-steam' }).Recommended) 'Office recommends inspecting a detected gaming launcher'
Assert-Alpha4 (-not ($gaming | Where-Object { $_.Rule.Id -eq 'startup-steam' }).Recommended) 'Gaming does not recommend removing Steam by default'
Assert-Alpha4 (($office | Where-Object { $_.Rule.Id -eq 'edge-background' }).Recommended) 'measured background browser influences recommendations'
Assert-Alpha4 (@($office | Where-Object { $_.Suggested -and $_.Rule.Risk -eq 'conditional' }).Count -eq 0) 'conditional changes are never preselected'

$state = Join-Path ([IO.Path]::GetTempPath()) ('ytf-alpha4-' + [guid]::NewGuid().ToString('N'))
$owner = '12345678-1234-1234-1234-123456789abc/S-1-5-21-1002'
try {
    $selection = @($office | Where-Object { $_.Rule.Id -in @('startup-steam','edge-background','power-balanced') })
    $result = Invoke-YtfApply $platform $state $owner $selection $adapter
    Assert-Alpha4 (@($result | Where-Object Status -eq 'applied').Count -eq 3) 'application, machine policy and power writes share verification'
    Assert-Alpha4 (-not $map['startup-steam'].Exists -and $map['edge-background'].Value -eq 0) 'startup removal and local policy work with different state shapes'
    $firstId = (Read-YtfJournal $state $owner).Transactions[0].Id
    $one = Invoke-YtfRestore $platform $state $owner $adapter $firstId 'startup-steam'
    Assert-Alpha4 ($one.Status -eq 'restored' -and $map['startup-steam'].Value -ceq $valid) 'point restore returns exact original signed-command fixture'
    Assert-Alpha4 ((Get-YtfHistory $state $owner | Where-Object Status -eq 'applied').Count -eq 2) 'point restore preserves sibling entries'
    $nextPlan = @(New-YtfPlan $platform Legacy Office $adapter)
    $power = $nextPlan | Where-Object { $_.Rule.Id -eq 'power-saver-battery' }
    $result = Invoke-YtfApply $platform $state $owner @($power) $adapter
    Assert-Alpha4 ($result.Status -eq 'applied') 'second power rule records an update to the shared active scheme'
    $older = Invoke-YtfRestore $platform $state $owner $adapter $firstId 'power-balanced'
    Assert-Alpha4 ($older.Code -eq 'newer-operation') 'point restore refuses an older operation on the same resource'
    $newer = Invoke-YtfRestore $platform $state $owner $adapter
    Assert-Alpha4 ($newer.Status -eq 'restored') 'latest power rule restores its original scheme'
    $older = Invoke-YtfRestore $platform $state $owner $adapter $firstId 'power-balanced'
    Assert-Alpha4 ($older.Status -eq 'restored' -and $map['power-balanced'].Value -eq $rules['power-balanced'].StartingValue) 'older power rule can restore once newer is resolved'
    $map['edge-background'] | Add-Member -NotePropertyName Blocked -NotePropertyValue 'managed'
    $managed = Invoke-YtfRestore $platform $state $owner $adapter $firstId 'edge-background'
    Assert-Alpha4 ($managed.Code -eq 'managed' -and $map['edge-background'].Value -eq 0) 'new management policy blocks rollback'
    $map['edge-background'].Blocked = $null
    Assert-Alpha4 ((Invoke-YtfRestore $platform $state $owner $adapter $firstId 'edge-background').Status -eq 'restored') 'policy rollback succeeds after external block is removed'

    $missingEvidence = $map['search-manual-hdd']
    $missingEvidence | Add-Member -NotePropertyName Eligibility -NotePropertyValue 'no-search-io-evidence'
    $notApplicable = New-YtfPlan $platform Legacy Gaming $adapter | Where-Object { $_.Rule.Id -eq 'search-manual-hdd' }
    Assert-Alpha4 ($notApplicable.Status -eq 'no-search-io-evidence') 'Windows Search is unchanged without measured process I/O'
    $missingEvidence.Eligibility = 'service-has-dependents'
    $notApplicable = New-YtfPlan $platform Legacy Gaming $adapter | Where-Object { $_.Rule.Id -eq 'search-manual-hdd' }
    Assert-Alpha4 ($notApplicable.Status -eq 'service-has-dependents') 'dependent services block the experiment'
    $missingEvidence.Eligibility = $null
    $standardSearch = New-YtfPlan $platform Standard Gaming $adapter | Where-Object { $_.Rule.Id -eq 'search-manual-hdd' }
    Assert-Alpha4 ($standardSearch.Status -eq 'experimental-profile' -and -not $standardSearch.Relevant) 'service mutation is blocked outside Legacy'
    $legacySearch = New-YtfPlan $platform Legacy Gaming $adapter | Where-Object { $_.Rule.Id -eq 'search-manual-hdd' }
    Assert-Alpha4 (-not $legacySearch.Suggested -and $legacySearch.Status -eq 'ready') 'eligible experiment remains an explicit choice'
    $service = Invoke-YtfApply $platform $state $owner @($legacySearch) $adapter
    Assert-Alpha4 ($service.Status -eq 'applied' -and $map['search-manual-hdd'].Value -eq 'Manual') 'service startup change uses the journal'
    Assert-Alpha4 ((Invoke-YtfRestore $platform $state $owner $adapter).Status -eq 'restored' -and
        $map['search-manual-hdd'].Value -eq 'DelayedAuto') 'service startup type restores exactly in the adapter simulation'

    $journal = Read-YtfJournal $state $owner
    ($journal.Transactions[0].Entries | Where-Object Id -eq 'edge-background').Before = New-TestState 'DWord' 1
    Save-YtfJson (Join-Path $state 'recovery.json') $journal
    $bad = $false
    try { Read-YtfJournal $state $owner } catch { $bad = $_.Exception.Message -eq 'invalid-entry' }
    Assert-Alpha4 $bad 'tampered machine policy backup fails closed'
} finally { Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue }

$pressure = @(Get-YtfPressureFindings ([pscustomobject]@{ CommittedMiB = 900; CommitLimitMiB = 1000; PageInputPerSecond = 20; DiskBytesPerSecond = 2MB }))
Assert-Alpha4 ($pressure.Count -eq 2 -and $pressure[1].Id -eq 'paging-with-disk') 'commit pressure and coincident I/O are reported independently'
$noDisk = @(Get-YtfPressureFindings ([pscustomobject]@{ CommittedMiB = 900; CommitLimitMiB = 1000; PageInputPerSecond = 20 }))
Assert-Alpha4 ($noDisk.Count -eq 1) 'missing disk data does not imply pagefile-related I/O'
$temp = Join-Path ([IO.Path]::GetTempPath()) ('ytf-alpha4-temp-' + [guid]::NewGuid().ToString('N'))
try {
    $null = [IO.Directory]::CreateDirectory($temp)
    $old = Join-Path $temp 'old.data'
    $recent = Join-Path $temp 'recent.data'
    [IO.File]::WriteAllText($old, 'four')
    [IO.File]::WriteAllText($recent, 'recent')
    [IO.File]::SetLastWriteTimeUtc($old, [DateTime]::UtcNow.AddDays(-8))
    $counted = Get-YtfTempPreview $temp
    Assert-Alpha4 ($counted.Count -eq 1 -and $counted.Bytes -eq 4 -and (Test-Path $old) -and (Test-Path $recent)) 'temp preview counts only old files and changes neither file'
    Assert-Alpha4 ((Get-YtfTempPreview $temp -Limit 1).LimitReached) 'temp preview stops at its bound'
} finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
$oldReport = [pscustomobject]@{
    Id = '12345678-1234-1234-1234-123456789abc'; Revision = ('a' * 40)
    Platform = [pscustomobject]@{ Architecture = 'x86'; Build = 19045 }
    Operations = @([pscustomobject]@{ Id = 'transparency'; Status = 'applied'; Code = 'verified' })
}
Assert-Alpha4 ((ConvertTo-YtfReportEnvelope $oldReport).version -eq '0.1.0-alpha.3') 'existing reports keep their Alpha 3 version on export'
Write-Output "Alpha 4: $count checks passed"
