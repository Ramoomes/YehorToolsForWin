#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
foreach ($file in @('Platform','Adapters','Startup','Engine','Catalog','Diagnostics','Console','Reports','Maintenance')) { . (Join-Path $root "Setup/$file.ps1") }
$checks = 0
function Assert-Alpha5($Condition, [string]$Name) {
    if (-not $Condition) { throw "FAILED: $Name" }
    $script:checks++
    Write-Output "ok $script:checks - $Name"
}
$catalog = @{}
Get-YtfRules | ForEach-Object { $catalog[$_.Id] = $_ }
Assert-Alpha5 (@($catalog.Values | Where-Object Introduced -ne 'Alpha6').Count -eq 33) '33 unique inherited applied-rule IDs'
Assert-Alpha5 (@($catalog.Values.Provider | Select-Object -Unique).Count -eq 9) 'nine distinct providers'
$legacy = Resolve-YtfJournalRule $catalog['edge-background'] ([pscustomobject]@{ Id = 'edge-background' })
$corrected = Resolve-YtfJournalRule $catalog['edge-background'] ([pscustomobject]@{ Id = 'edge-background'; RuleRevision = 2 })
Assert-Alpha5 ($legacy.Key -ceq 'SOFTWAREPoliciesMicrosoftEdge' -and $corrected.Key -ceq 'SOFTWARE\Policies\Microsoft\Edge') 'journal paths are bound to the originating revision'
Assert-Alpha5 ($legacy.Resource -ne $corrected.Resource) 'unrelated legacy and current values use different conflict identities'
$os = [pscustomobject]@{ BuildNumber = '19045'; Version = '10.0.19045'; ProductType = 1; Caption = 'Windows 10' }
$platform = Resolve-YtfPlatform $os AMD64 9
$owner = '12345678-1234-1234-1234-123456789abc/S-1-5-21-1002'
function New-Alpha5State([string]$Kind, $Value, [string]$Binding) {
    if (-not $Kind) { return [pscustomobject]@{ KeyExists = $true; Exists = $false; Kind = $null; Value = $null } }
    [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = $Kind; Value = $Value; Binding = $Binding }
}

$path = Join-Path ([IO.Path]::GetTempPath()) ('ytf-a5-tests-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($path)
try {
    $state = @{
        'SOFTWAREPoliciesMicrosoftEdge' = New-Alpha5State DWord 0
        'SOFTWARE\Policies\Microsoft\Edge' = New-Alpha5State DWord 0
    }
    $writes = [Collections.Generic.List[string]]::new()
    $adapter = @{
        Read = { param($Rule) $state[$Rule.Key] }.GetNewClosure()
        Write = { param($Rule,$Snapshot) $writes.Add($Rule.Key); $state[$Rule.Key] = $Snapshot }.GetNewClosure()
    }
    $oldId = 'a' * 32
    $newId = 'b' * 32
    $before = New-Alpha5State $null $null
    $after = Get-YtfTarget $catalog['edge-background']
    $journal = [pscustomobject]@{ Schema = 1; Owner = $owner; Transactions = @(
        [pscustomobject]@{ Id = $oldId; Entries = @([pscustomobject]@{ Id = 'edge-background'; Status = 'pending'; Before = $before; After = $after }) },
        [pscustomobject]@{ Id = $newId; Entries = @([pscustomobject]@{ Id = 'edge-background'; RuleRevision = 2; Status = 'applied'; Before = $before; After = $after }) }
    ) }
    $journalPath = Join-Path $path 'recovery.json'
    Save-YtfJson $journalPath $journal
    $restored = Invoke-YtfRestore $platform $path $owner $adapter $oldId 'edge-background'
    Assert-Alpha5 ($restored.Status -eq 'restored' -and $writes.Count -eq 1 -and $writes[0] -ceq 'SOFTWAREPoliciesMicrosoftEdge') 'old pending operation can restore its original path safely'
    Assert-Alpha5 ($state[$corrected.Key].Exists -and $state[$corrected.Key].Value -eq 0) 'restoring an Alpha 4 operation preserves the corrected key'
    Invoke-YtfRestoreAll $platform $path $owner $adapter | Out-Null
    Assert-Alpha5 (-not $state[$corrected.Key].Exists) 'restore-all reverts the remaining independent mutation'

    $multi = Get-YtfTarget $catalog['store-news-weather-background']
    Assert-Alpha5 ((Test-YtfSnapshot $catalog['store-news-weather-background'] $multi) -and (Test-YtfSameState $multi $multi)) 'multi-string targets verify by content'
    $badMulti = New-Alpha5State MultiString @('unknown','Microsoft.BingWeather_8wekyb3d8bbwe')
    Assert-Alpha5 (-not (Test-YtfSnapshot $catalog['store-news-weather-background'] $badMulti)) 'unknown per-app restriction is rejected'

    $task = $catalog['task-logon-steam']
    $start = New-Alpha5State TaskEnabled 1 ('e' * 64)
    $store = @{ Current = $start }
    $taskAdapter = @{
        Read = { param($Rule) $store.Current }.GetNewClosure()
        Write = {
            param($Rule,$Snapshot)
            $store.Current = [pscustomobject]@{
                KeyExists = $true; Exists = $true; Kind = $Snapshot.Kind; Value = $Snapshot.Value; Binding = $Snapshot.Binding
            }
        }.GetNewClosure()
    }
    $plan = @([pscustomobject]@{ Rule = $task; Current = $start; Status = 'ready' })
    $first = Invoke-YtfApply $platform $path $owner $plan $taskAdapter
    Assert-Alpha5 ($first.Status -eq 'applied' -and $store.Current.Value -eq 0) 'task state is applied and verified with bound definition'
    $store.Current.Binding = 'f' * 64
    $conflict = Invoke-YtfRestore $platform $path $owner $taskAdapter
    Assert-Alpha5 ($conflict.Code -eq 'external-change' -and $store.Current.Value -eq 0) 'modified task definition cannot be enabled by a stale journal'
    $store.Current.Binding = 'e' * 64
    Assert-Alpha5 ((Invoke-YtfRestore $platform $path $owner $taskAdapter).Status -eq 'restored' -and $store.Current.Value -eq 1) 'unchanged task can restore its Enabled bit'
} finally { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue }

$taskXml = '<Task><Settings><Enabled>{0}</Enabled></Settings><Actions><Exec><Command>{1}</Command></Exec></Actions></Task>'
$f1 = Get-YtfTaskFingerprint '\Steam' ($taskXml -f 'true','steam.exe')
$f2 = Get-YtfTaskFingerprint '\Steam' ($taskXml -f 'false','steam.exe')
$f3 = Get-YtfTaskFingerprint '\Steam' ($taskXml -f 'false','different.exe')
Assert-Alpha5 ($f1 -ceq $f2 -and $f1 -cne $f3) 'task binding ignores only enabled state and preserves action identity'
$sid = 'S-1-5-21-1002'
$candidate = [pscustomobject]@{
    TaskName = 'Steam Startup'; TaskPath = '\'; Settings = @{ Enabled = $true }
    Actions = @([pscustomobject]@{ CimClass = @{ CimClassName = 'MSFT_TaskExecAction' } })
    Triggers = @([pscustomobject]@{ CimClass = @{ CimClassName = 'MSFT_TaskLogonTrigger' }; Enabled = $true; UserId = $sid })
    Principal = @{ UserId = $sid; LogonType = 'Interactive'; RunLevel = 'Limited' }
}
Assert-Alpha5 (Test-YtfOwnedLogonTask $candidate $sid) 'known registration shape has a single interactive logon action'
$candidate.Principal.RunLevel = 'Highest'
Assert-Alpha5 (-not (Test-YtfOwnedLogonTask $candidate $sid)) 'privileged scheduled tasks are never selected'
$candidate.Principal.RunLevel = 'Limited'
$candidate.Triggers[0].UserId = 'S-1-5-21-9000'
Assert-Alpha5 (-not (Test-YtfOwnedLogonTask $candidate $sid)) 'another user logon trigger is not eligible'
$candidate.Triggers[0].UserId = $sid
$candidate.TaskPath = '\Microsoft\Windows\Test\'
Assert-Alpha5 (-not (Test-YtfOwnedLogonTask $candidate $sid)) 'system tasks are excluded'

$volume = [pscustomobject]@{ DriveType = 'Fixed'; FileSystem = 'NTFS'; HealthStatus = 'Healthy'; Size = 100GB; SizeRemaining = 20GB }
$disk = [pscustomobject]@{ MediaType = 'SSD'; BusType = 'NVMe'; HealthStatus = 'Healthy' }
Assert-Alpha5 ((Resolve-YtfVolumeAction $volume $disk $false) -eq 'ReTrim') 'healthy SSD selects ReTrim only'
$disk.BusType = 'SATA'; $disk.MediaType = 'HDD'
Assert-Alpha5 ((Resolve-YtfVolumeAction $volume $disk $false) -eq 'Defrag') 'healthy HDD with spare space selects Defrag'
$volume.SizeRemaining = 10GB
Assert-Alpha5 (-not (Resolve-YtfVolumeAction $volume $disk $false)) 'full HDD is not defragmented'
$volume.SizeRemaining = 20GB
Assert-Alpha5 (-not (Resolve-YtfVolumeAction $volume $disk $true)) 'uncorrected errors block maintenance'
$disk.HealthStatus = 'Warning'
Assert-Alpha5 (-not (Resolve-YtfVolumeAction $volume $disk $false)) 'unhealthy drive is excluded'
$temp = [pscustomobject]@{ PSIsContainer = $false; Name = 'sample.tmp'; Attributes = 0; LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-20) }
Assert-Alpha5 (Test-YtfOldTemporaryFile $temp ([DateTime]::UtcNow.AddDays(-14))) 'only old temporary files qualify'
$temp.Name = 'notes.txt'
Assert-Alpha5 (-not (Test-YtfOldTemporaryFile $temp ([DateTime]::UtcNow.AddDays(-14)))) 'ordinary documents are excluded'

$appList = [pscustomobject]@{ BackgroundApps = @([pscustomobject]@{ Name='msedge'; BackgroundOnly=$true }) }
Assert-Alpha5 ([bool](Get-YtfRecommendationReason $catalog['edge-background'] Standard Office $appList)) 'Standard recommends measured background activity'
Assert-Alpha5 (-not (Get-YtfRecommendationReason $catalog['startup-onedrive'] Lightweight Office $appList)) 'Office keeps cloud sync at sign-in'
Assert-Alpha5 (-not (Get-YtfRecommendationReason $catalog['startup-discord'] Legacy Gaming $appList)) 'Gaming keeps Discord at sign-in'
$starter = New-Alpha5State StartupCommand '"C:\Apps\Steam\steam.exe" -silent'
Assert-Alpha5 ([bool](Get-YtfRecommendationReason $catalog['startup-steam'] Legacy Office $appList)) 'Legacy Office reviews unnecessary game launchers'
Write-Output "Alpha 5: $checks checks passed"
