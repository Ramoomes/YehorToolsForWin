function Test-YtfSnapshot($Rule, $Snapshot) {
    if ($null -eq $Snapshot -or $Snapshot.Exists -isnot [bool]) { return $false }
    if (-not $Snapshot.Exists) { return ($null -eq $Snapshot.Kind -and $null -eq $Snapshot.Value) }
    if ($Snapshot.Kind -cne $Rule.Kind) { return $false }
    if ($Rule.Kind -in @('TaskEnabled','FolderEnabled')) {
        return (($Snapshot.Value -is [int] -or $Snapshot.Value -is [long]) -and $Snapshot.Value -in @(0,1) -and
            $Snapshot.Binding -is [string] -and $Snapshot.Binding -cmatch '^[0-9a-f]{64}$')
    }
    if ($Rule.Kind -in @('PowerScheme','ServiceMode')) {
        return ($Snapshot.Value -is [string] -and $Snapshot.Value -in (@($Rule.StartingValue) + @($Rule.Target)))
    }
    if ($Rule.Kind -eq 'MultiString') {
        return ($Snapshot.Value -is [array] -and $Snapshot.Value.Count -eq $Rule.Target.Count -and
            @($Snapshot.Value | Where-Object { $_ -isnot [string] -or $_ -cnotin $Rule.Target }).Count -eq 0 -and
            @($Snapshot.Value | Select-Object -Unique).Count -eq $Rule.Target.Count)
    }
    if ($Rule.Kind -eq 'StartupCommand') {
        return ($Snapshot.Value -is [string] -and [bool](Get-YtfStartupExecutable $Rule $Snapshot.Value))
    }
    if ($Rule.Kind -eq 'String') { return ($Snapshot.Value -is [string] -and $Snapshot.Value -cmatch '^[01]$') }
    $accepted = if ($Rule.AllowedValues) { $Rule.AllowedValues } else { @(0, 1) }
    return (($Snapshot.Value -is [int] -or $Snapshot.Value -is [long]) -and $Snapshot.Value -in $accepted)
}

function Test-YtfOriginal($Rule, $Snapshot) {
    if (-not (Test-YtfSnapshot $Rule $Snapshot)) { return $false }
    switch ($Rule.Provider) {
        MachineRegistry { return (-not $Snapshot.Exists) }
        Startup { return $Snapshot.Exists }
        { $_ -in @('Task','StartupFolder') } { return ($Snapshot.Exists -and $Snapshot.Value -eq 1) }
        { $_ -in @('Power','Service','Defender') } { return ($Snapshot.Exists -and $Snapshot.Value -cin @($Rule.StartingValue)) }
        default { return $true }
    }
}

function Test-YtfSameState($Left, $Right) {
    if ($null -eq $Left -or $null -eq $Right) { return $false }
    if ($Left.Exists -ne $Right.Exists -or $Left.Kind -cne $Right.Kind) { return $false }
    if ($Left.Kind -in @('TaskEnabled','FolderEnabled') -and $Left.Binding -cne $Right.Binding) { return $false }
    if ($Left.Kind -eq 'MultiString') {
        return ($Left.Value.Count -eq $Right.Value.Count -and
            [string]::Join([char]31, [string[]]$Left.Value) -ceq [string]::Join([char]31, [string[]]$Right.Value))
    }
    return ($Left.Value -ceq $Right.Value)
}

function Save-YtfJson([string]$Path, $Value, [long]$MaxBytes = [long]::MaxValue) {
    $directory = Split-Path -Parent $Path
    $temporary = Join-Path $directory ('.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $data = [Text.Encoding]::UTF8.GetBytes(($Value | ConvertTo-Json -Depth 12))
        if ($data.LongLength -gt $MaxBytes) { throw 'Размер журнала превышает безопасный предел.' }
        $stream = [IO.File]::Open($temporary, 'CreateNew', 'Write', 'None')
        try {
            $stream.Write($data, 0, $data.Length)
            $stream.Flush($true)
        } finally { $stream.Dispose() }
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $Path) }
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

function Enter-YtfLock([string]$State, [string]$Owner) {
    if ($Owner -notmatch '^(?<machine>[0-9a-f-]{36})/(?<user>S-[0-9-]+)$') { throw 'invalid-owner' }
    $name = "YehorToolsForWin-$($Matches.user)"
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { $name = "Global\" + $name }
    $mutex = New-Object System.Threading.Mutex($false, $name)
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw 'Другая операция YehorSetup уже выполняется.' }
        $null = [IO.Directory]::CreateDirectory($State)
        $file = [IO.File]::Open((Join-Path $State 'operation.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        return @{ Mutex = $mutex; File = $file }
    } catch {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
        throw
    }
}

function Exit-YtfLock($Lock) {
    try { $Lock.File.Dispose() } finally {
        try { $Lock.Mutex.ReleaseMutex() } finally { $Lock.Mutex.Dispose() }
    }
}

function Enter-YtfMachineLock([string]$Owner) {
    $name = 'YehorToolsForWin-Machine-' + ($Owner -split '/', 2)[0]
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { $name = 'Global\' + $name }
    $mutex = New-Object System.Threading.Mutex($false, $name)
    try {
        $acquired = $false
        try { $acquired = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw 'Другая операция уже выполняет изменение для всего ПК.' }
        return $mutex
    } catch { $mutex.Dispose(); throw }
}

function Exit-YtfMachineLock($Mutex) {
    if ($Mutex) {
        try { $Mutex.ReleaseMutex() } finally { $Mutex.Dispose() }
    }
}

function Resolve-YtfJournalRule($Rule, $Entry) {
    $revision = if ($null -eq $Entry.RuleRevision) { 1 } else { $Entry.RuleRevision }
    if ($revision -isnot [int] -and $revision -isnot [long]) { throw 'invalid-rule-revision' }
    if ($revision -eq $Rule.RuleRevision) { return $Rule }
    if ($revision -ne 1 -or $Rule.RuleRevision -ne 2) { throw 'unsupported-rule-revision' }
    $priorKey = switch ($Rule.Id) {
        'edge-startup-boost' { 'SOFTWAREPoliciesMicrosoftEdge' }
        'edge-background' { 'SOFTWAREPoliciesMicrosoftEdge' }
        'chrome-background' { 'SOFTWAREPoliciesGoogleChrome' }
        'delivery-no-peers' { 'SOFTWAREPoliciesMicrosoftWindowsDeliveryOptimization' }
        'startup-steam' { 'SoftwareMicrosoftWindowsCurrentVersionRun' }
        'startup-spotify' { 'SoftwareMicrosoftWindowsCurrentVersionRun' }
        default { throw 'invalid-legacy-rule' }
    }
    $legacy = $Rule.PSObject.Copy()
    $legacy.Key = $priorKey
    $legacy.RuleRevision = 1
    $legacy.Resource = "$($Rule.Resource)-alpha4"
    return $legacy
}

function Read-YtfJournal([string]$State, [string]$Owner) {
    $path = Join-Path $State 'recovery.json'
    if (-not [IO.File]::Exists($path)) { return [pscustomobject]@{ Schema = 1; Owner = $Owner; Transactions = @() } }
    if ((Get-Item -LiteralPath $path).Length -gt 4194304) { throw 'Журнал восстановления слишком большой.' }
    $journal = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -eq $journal -or $journal.Schema -ne 1 -or $journal.Owner -cne $Owner -or $journal.Transactions -isnot [array]) {
        throw 'Неверный журнал восстановления или другая учётная запись/установка Windows.'
    }
    $rules = @{}
    foreach ($rule in Get-YtfRules) { $rules[$rule.Id] = $rule }
    $ids = @{}
    foreach ($transaction in $journal.Transactions) {
        if ($transaction.Id -notmatch '^[0-9a-f]{32}$' -or $transaction.Entries -isnot [array] -or $ids.ContainsKey($transaction.Id)) { throw 'invalid-transaction' }
        $ids[$transaction.Id] = $true
        $seen = @{}
        foreach ($entry in $transaction.Entries) {
            if ($entry.Id -isnot [string] -or -not $rules.ContainsKey($entry.Id) -or $seen.ContainsKey($entry.Id)) { throw 'invalid-rule' }
            $seen[$entry.Id] = $true
            $rule = Resolve-YtfJournalRule $rules[$entry.Id] $entry
            $target = Get-YtfTarget $rule $entry.Before
            if ($entry.Status -notin @('pending', 'applied', 'restored') -or
                -not (Test-YtfOriginal $rule $entry.Before) -or -not (Test-YtfSnapshot $rule $entry.After) -or
                -not (Test-YtfSameState $entry.After $target)) {
                throw 'invalid-entry'
            }
        }
    }
    return $journal
}

function Invoke-YtfApply($Platform, [string]$State, [string]$Owner, [object[]]$Selection, $Adapter, [ValidatePattern('^[a-f0-9]{32}$')][string]$OperationId) {
    if (-not $Platform.Supported) { throw 'unsupported-platform' }
    $rules = @{}
    foreach ($rule in Get-YtfRules) { $rules[$rule.Id] = $rule }
    $lock = Enter-YtfLock $State $Owner
    $machineLock = $null
    try {
        $path = Join-Path $State 'recovery.json'
        $journal = Read-YtfJournal $State $Owner
        if ($OperationId -and $OperationId -in $journal.Transactions.Id) { throw 'operation-already-started' }
        foreach ($old in $journal.Transactions) {
            if (@($old.Entries | Where-Object Status -eq 'pending').Count) { throw 'Сначала восстановите незавершённую операцию.' }
        }
        if ($journal.Transactions.Count -ge 512) {
            $restored = @($journal.Transactions | Where-Object {
                @($_.Entries | Where-Object Status -ne 'restored').Count -eq 0
            })
            $keep = @($restored | Select-Object -Last 32 | ForEach-Object Id)
            $journal.Transactions = @($journal.Transactions | Where-Object { $_.Id -notin $restored.Id -or $_.Id -in $keep })
        }
        if ($journal.Transactions.Count -ge 512) { throw 'Восстановите старые настройки перед созданием новой операции.' }
        $transaction = [pscustomobject]@{
            Id = $(if ($OperationId) { $OperationId } else { [guid]::NewGuid().ToString('N') })
            StartedUtc = [DateTime]::UtcNow.ToString('o')
            Entries = @()
        }
        $journal.Transactions += $transaction
        $done = 0
        $touched = @{}
        foreach ($item in $Selection) {
            $id = [string]$item.Rule.Id
            $rule = $rules[$id]
            if (-not $rule -or -not (Test-YtfRulePlatform $rule $Platform) -or $item.Status -ne 'ready' -or $touched.ContainsKey($rule.Resource)) {
                [pscustomobject]@{ Id = $id; Status = 'skipped'; Code = 'ineligible' }
                continue
            }
            $done++
            Write-Progress -Activity 'YehorSetup' -Status $rule.Name -PercentComplete ([int](100 * ($done - 1) / $Selection.Count))
            try {
                if ($rule.Access -eq 'Administrator' -and -not $machineLock) { $machineLock = Enter-YtfMachineLock $Owner }
                $current = & $Adapter.Read $rule $Adapter
            } catch {
                [pscustomobject]@{ Id = $id; Status = 'skipped'; Code = 'read-failed' }
                continue
            }
            $target = Get-YtfTarget $rule $current
            if ((Get-YtfCurrentStatus $rule $current $target) -ne 'ready' -or -not (Test-YtfOriginal $rule $current) -or -not (Test-YtfSameState $current $item.Current)) {
                [pscustomobject]@{ Id = $id; Status = 'skipped'; Code = 'changed-since-preview' }
                continue
            }
            if (Test-YtfSameState $current $target) {
                [pscustomobject]@{ Id = $id; Status = 'skipped'; Code = 'already-set' }
                continue
            }
            $entry = [pscustomobject]@{ Id = $id; RuleRevision = $rule.RuleRevision; Status = 'pending'; Before = $current; After = $target }
            $transaction.Entries += $entry
            Save-YtfJson $path $journal 4MB
            try {
                $rechecked = & $Adapter.Read $rule $Adapter
                if ((Get-YtfCurrentStatus $rule $rechecked $target) -ne 'ready' -or -not (Test-YtfSameState $rechecked $current)) {
                    $entry.Status = 'restored'
                    Save-YtfJson $path $journal 4MB
                    [pscustomobject]@{ Id = $id; Status = 'skipped'; Code = 'changed-since-preview' }
                    continue
                }
                & $Adapter.Write $rule $target $Adapter
                $actual = & $Adapter.Read $rule $Adapter
                if (-not $actual.KeyExists -or $actual.Blocked -or -not (Test-YtfSameState $actual $target)) { throw 'verify-failed' }
                $touched[$rule.Resource] = $true
                $entry.Status = 'applied'
                Save-YtfJson $path $journal 4MB
                [pscustomobject]@{ Id = $id; Status = 'applied'; Code = 'verified' }
            } catch {
                Write-Verbose $_.Exception.Message
                [pscustomobject]@{ Id = $id; Status = 'interrupted'; Code = 'recover-before-retry' }
                break
            }
        }
    } finally {
        Write-Progress -Activity 'YehorSetup' -Completed
        try { Exit-YtfMachineLock $machineLock } finally { Exit-YtfLock $lock }
    }
}

function Invoke-YtfRestore($Platform, [string]$State, [string]$Owner, $Adapter, [string]$TransactionId, [string]$RuleId) {
    if (-not $Platform.Supported) { throw 'unsupported-platform' }
    $lock = Enter-YtfLock $State $Owner
    $machineLock = $null
    try {
        $path = Join-Path $State 'recovery.json'
        $journal = Read-YtfJournal $State $Owner
        $rules = @{}
        foreach ($rule in Get-YtfRules) { $rules[$rule.Id] = $rule }
        $newer = @{}
        for ($i = $journal.Transactions.Count - 1; $i -ge 0; $i--) {
            $transaction = $journal.Transactions[$i]
            $active = @($transaction.Entries | Where-Object Status -ne 'restored')
            if ($active.Count -eq 0) { continue }
            if ($TransactionId -and $transaction.Id -cne $TransactionId) {
                foreach ($entry in $active) { $newer[(Resolve-YtfJournalRule $rules[$entry.Id] $entry).Resource] = $true }
                continue
            }
            if ($RuleId) { $active = @($active | Where-Object Id -eq $RuleId) }
            if ($active.Count -eq 0) {
                if ($TransactionId) { return }
                foreach ($entry in $transaction.Entries | Where-Object Status -ne 'restored') { $newer[(Resolve-YtfJournalRule $rules[$entry.Id] $entry).Resource] = $true }
                continue
            }
            [array]::Reverse($active)
            foreach ($entry in $active) {
                $rule = Resolve-YtfJournalRule $rules[$entry.Id] $entry
                if (-not (Test-YtfRulePlatform $rule $Platform)) {
                    [pscustomobject]@{ Id = $entry.Id; Status = 'blocked'; Code = 'unsupported' }
                    continue
                }
                if ($newer.ContainsKey($rule.Resource)) {
                    [pscustomobject]@{ Id = $entry.Id; Status = 'blocked'; Code = 'newer-operation' }
                    continue
                }
                try {
                    if ($rule.Access -eq 'Administrator' -and -not $machineLock) { $machineLock = Enter-YtfMachineLock $Owner }
                    $current = & $Adapter.Read $rule $Adapter
                    if ($current.Blocked) {
                        [pscustomobject]@{ Id = $entry.Id; Status = 'blocked'; Code = $current.Blocked }
                        continue
                    }
                    if (-not $current.KeyExists -or
                        (-not (Test-YtfSameState $current $entry.Before) -and -not (Test-YtfSameState $current $entry.After))) {
                        [pscustomobject]@{ Id = $entry.Id; Status = 'blocked'; Code = 'external-change' }
                        continue
                    }
                    if (-not (Test-YtfSameState $current $entry.Before)) {
                        $rechecked = & $Adapter.Read $rule $Adapter
                        if ($rechecked.Blocked -or -not $rechecked.KeyExists -or -not (Test-YtfSameState $rechecked $current)) {
                            [pscustomobject]@{ Id = $entry.Id; Status = 'blocked'; Code = 'external-change' }
                            continue
                        }
                        & $Adapter.Write $rule $entry.Before $Adapter
                        $verified = & $Adapter.Read $rule $Adapter
                        if (-not $verified.KeyExists -or -not (Test-YtfSameState $verified $entry.Before)) { throw 'restore-verify-failed' }
                    }
                    $entry.Status = 'restored'
                    Save-YtfJson $path $journal 4MB
                    [pscustomobject]@{ Id = $entry.Id; Status = 'restored'; Code = 'verified' }
                } catch {
                    [pscustomobject]@{ Id = $entry.Id; Status = 'blocked'; Code = 'restore-failed' }
                }
            }
            return
        }
    } finally { try { Exit-YtfMachineLock $machineLock } finally { Exit-YtfLock $lock } }
}

function Get-YtfHistory([string]$State, [string]$Owner) {
    $journal = Read-YtfJournal $State $Owner
    foreach ($transaction in $journal.Transactions) {
        foreach ($entry in $transaction.Entries) {
            [pscustomobject]@{ Transaction = $transaction.Id; StartedUtc = $transaction.StartedUtc; Rule = $entry.Id; Status = $entry.Status }
        }
    }
}

function Invoke-YtfRestoreAll($Platform, [string]$State, [string]$Owner, $Adapter) {
    $history = @(Get-YtfHistory $State $Owner | Where-Object Status -ne 'restored' | Select-Object -ExpandProperty Transaction -Unique)
    [array]::Reverse($history)
    foreach ($transaction in $history) {
        $results = @(Invoke-YtfRestore $Platform $State $Owner $Adapter $transaction)
        $results
        if (@($results | Where-Object Status -eq 'blocked').Count) { return }
    }
}
