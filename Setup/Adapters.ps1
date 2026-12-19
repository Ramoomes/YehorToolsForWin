function Get-YtfNativeView {
    if ([Environment]::Is64BitOperatingSystem) { return 'Registry64' }
    return 'Registry32'
}

function Get-YtfRegistrySnapshot([string]$Hive, [string]$Key, [string]$Name, [string]$View) {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($Hive, $View)
    try {
        $handle = $base.OpenSubKey($Key)
        if (-not $handle) { return [pscustomobject]@{ KeyExists = $false; Exists = $false; Kind = $null; Value = $null } }
        try {
            if ($Name -notin $handle.GetValueNames()) {
                return [pscustomobject]@{ KeyExists = $true; Exists = $false; Kind = $null; Value = $null }
            }
            [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = [string]$handle.GetValueKind($Name); Value = $handle.GetValue($Name, $null, 'DoNotExpandEnvironmentNames') }
        } finally { $handle.Dispose() }
    } finally { $base.Dispose() }
}

function Set-YtfRegistrySnapshot([string]$Hive, [string]$Key, [string]$Name, [string]$View, $Snapshot, [switch]$CreateKey) {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($Hive, $View)
    try {
        $handle = $base.OpenSubKey($Key, $true)
        if (-not $handle -and $Snapshot.Exists -and $CreateKey) { $handle = $base.CreateSubKey($Key) }
        if (-not $handle) {
            if (-not $Snapshot.Exists -and $CreateKey) { return }
            throw 'registry-key-missing'
        }
        try {
            if ($Snapshot.Exists) {
                $kind = if ($Snapshot.Kind -eq 'StartupCommand') { 'String' } else { $Snapshot.Kind }
                $value = if ($kind -eq 'DWord') { [int]$Snapshot.Value } else { [string]$Snapshot.Value }
                $handle.SetValue($Name, $value, [Microsoft.Win32.RegistryValueKind]$kind)
                $handle.Flush()
            } else { $handle.DeleteValue($Name, $false); $handle.Flush() }
        } finally { $handle.Dispose() }
    } finally { $base.Dispose() }
}

function Test-YtfAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } finally { $identity.Dispose() }
}

function Test-YtfUnmanagedComputer {
    $computer = Get-CimInstance Win32_ComputerSystem -Property PartOfDomain -OperationTimeoutSec 5 -ErrorAction Stop
    if ($null -eq $computer.PartOfDomain -or $computer.PartOfDomain) { return $false }
    $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', (Get-YtfNativeView))
    try {
        foreach ($path in @('SYSTEM\CurrentControlSet\Control\CloudDomainJoin\JoinInfo', 'SOFTWARE\Microsoft\Provisioning\OMADM\Accounts')) {
            $key = $machine.OpenSubKey($path)
            if ($key) {
                try { if ($key.SubKeyCount -gt 0) { return $false } } finally { $key.Dispose() }
            }
        }
        return $true
    } finally { $machine.Dispose() }
}

function Get-YtfBrowserMajor([string]$Application) {
    $relative = if ($Application -eq 'Edge') { 'Microsoft\Edge\Application\msedge.exe' } else { 'Google\Chrome\Application\chrome.exe' }
    $best = 0
    foreach ($base in @($env:ProgramW6432, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA) | Where-Object { $_ } | Select-Object -Unique) {
        $file = Join-Path $base $relative
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $version = (Get-Item -LiteralPath $file).VersionInfo
            if ($version.FileMajorPart -gt $best) { $best = $version.FileMajorPart }
        }
    }
    return $best
}

function Get-YtfStartupExecutable($Rule, [string]$Value) {
    if ($Value.Length -gt 1024 -or $Value -notmatch '^"(?<file>[A-Za-z]:\\[^"\r\n]+)" (?<flags>[^"\r\n]+)$') { return }
    $file = $Matches.file
    $flags = $Matches.flags
    if ($flags -notmatch ('^(?:' + $Rule.Arguments + ')$') -or ($file -split '\\')[-1] -ine $Rule.FileName) { return }
    return $file
}

function Test-YtfStartupExecutable($Rule, [string]$Value) {
    $file = Get-YtfStartupExecutable $Rule $Value
    if (-not $file -or -not (Test-Path -LiteralPath $file -PathType Leaf)) { return $false }
    $signature = Get-AuthenticodeSignature -LiteralPath $file -ErrorAction Stop
    if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate) { return $false }
    $publisher = $signature.SignerCertificate.GetNameInfo('SimpleName', $false)
    return ($publisher -match ('^(?:' + $Rule.Publisher + ')$'))
}

function Get-YtfPowerIds([string]$Text) {
    foreach ($match in [regex]::Matches($Text, '(?i)\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b')) {
        $match.Value.ToLowerInvariant()
    }
}

function Invoke-YtfPowerCfg([string[]]$Arguments) {
    $output = & (Join-Path ([Environment]::SystemDirectory) 'powercfg.exe') @Arguments
    if ($LASTEXITCODE -ne 0) { throw 'powercfg-failed' }
    return ($output -join ' ')
}

function Get-YtfPowerSnapshot($Rule) {
    $active = @(Get-YtfPowerIds (Invoke-YtfPowerCfg @('/getactivescheme')))
    if ($active.Count -ne 1) { throw 'powercfg-unrecognized-output' }
    $schemes = @(Get-YtfPowerIds (Invoke-YtfPowerCfg @('/list')))
    $result = [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = 'PowerScheme'; Value = $active[0]; Eligibility = $null }
    if ($Rule.StartingValue -notin $schemes -or $Rule.Target -notin $schemes) { $result.Eligibility = 'scheme-unavailable' }
    elseif ($active[0] -notin @($Rule.StartingValue, $Rule.Target)) { $result.Eligibility = 'different-scheme' }
    elseif ($Rule.BatteryOnly -and $active[0] -ne $Rule.Target) {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        if ([Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -ne 'Offline' -or
            [Windows.Forms.SystemInformation]::PowerStatus.BatteryChargeStatus.HasFlag([Windows.Forms.BatteryChargeStatus]::NoSystemBattery) -or
            [Windows.Forms.SystemInformation]::PowerStatus.BatteryChargeStatus -eq 'Unknown') {
            $result.Eligibility = 'not-on-battery'
        }
    }
    return $result
}

function Resolve-YtfSearchMode([string]$StartType, $DelayedStart) {
    if ($StartType -eq 'Manual') { return 'Manual' }
    if ($StartType -eq 'Automatic' -and $DelayedStart.Exists -and $DelayedStart.Kind -eq 'DWord' -and $DelayedStart.Value -eq 1) {
        return 'DelayedAuto'
    }
    return $null
}

function Get-YtfSearchSnapshot {
    $service = Get-Service -Name WSearch -ErrorAction SilentlyContinue
    if (-not $service) { return [pscustomobject]@{ Blocked = 'service-unavailable' } }
    $delay = Get-YtfRegistrySnapshot LocalMachine 'SYSTEM\CurrentControlSet\Services\WSearch' 'DelayedAutoStart' (Get-YtfNativeView)
    $mode = Resolve-YtfSearchMode ([string]$service.StartType) $delay
    if (-not $mode) { return [pscustomobject]@{ Blocked = 'service-mode-unrecognized' } }
    $result = [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = 'ServiceMode'; Value = $mode; Eligibility = $null }
    if ($mode -eq 'Manual') { return $result }
    if (@($service.DependentServices).Count) { $result.Eligibility = 'service-has-dependents'; return $result }
    $disk = Get-YtfSystemPhysicalDisk $env:SystemDrive
    if (-not $disk -or $disk.MediaType -ne 'HDD' -or $disk.HealthStatus -ne 'Healthy') {
        $result.Eligibility = 'no-healthy-system-hdd'
        return $result
    }
    $instance = Get-CimInstance Win32_Service -Filter "Name='WSearch' AND State='Running'" -OperationTimeoutSec 5 -ErrorAction Stop
    $counter = Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -Filter "Name='SearchIndexer'" -OperationTimeoutSec 5 -ErrorAction Stop
    if (-not $instance.ProcessId -or $instance.ProcessId -ne $counter.IDProcess -or $counter.IODataBytesPersec -lt 1MB) {
        $result.Eligibility = 'no-search-io-evidence'
    }
    return $result
}

function New-YtfAdapter {
    $view = Get-YtfNativeView
    $admin = Test-YtfAdmin
    $machineAllowed = $false
    if ($admin) {
        try { $machineAllowed = Test-YtfUnmanagedComputer } catch { Write-Verbose $_.Exception.Message }
    }
    @{
        View = $view
        Admin = $admin
        MachineAllowed = $machineAllowed
        Read = {
            param($Rule, $Context)
            Get-YtfAdapterState $Rule $Context.View $Context.Admin $Context.MachineAllowed
        }
        Write = {
            param($Rule, $Snapshot, $Context)
            Set-YtfAdapterState $Rule $Snapshot $Context.View $Context.Admin $Context.MachineAllowed
        }
    }
}

function Get-YtfAdapterState($Rule, [string]$View, [bool]$Admin, [bool]$MachineAllowed) {
    if ($Rule.Access -eq 'Administrator') {
        if (-not $Admin) { return [pscustomobject]@{ Blocked = 'requires-admin' } }
        if (-not $MachineAllowed) { return [pscustomobject]@{ Blocked = 'managed-computer' } }
    }
    switch ($Rule.Provider) {
        UserRegistry {
            $state = Get-YtfRegistrySnapshot CurrentUser $Rule.Key $Rule.ValueName Default
            if ($Rule.Id -eq 'game-background-recording') {
                $state | Add-Member -NotePropertyName Managed -NotePropertyValue (Test-YtfGameDvrPolicy)
            }
            return $state
        }
        MachineRegistry {
            $state = Get-YtfRegistrySnapshot LocalMachine $Rule.Key $Rule.ValueName $View
            if ($Rule.Application -and (Get-YtfBrowserMajor $Rule.Application) -lt $Rule.MinVersion) {
                $state | Add-Member -NotePropertyName Eligibility -NotePropertyValue 'application-unavailable'
            }
            $user = Get-YtfRegistrySnapshot CurrentUser $Rule.Key $Rule.ValueName $View
            if ($user.Exists) { $state | Add-Member -NotePropertyName Blocked -NotePropertyValue 'managed' }
            if ($Rule.Id -eq 'delivery-no-peers') {
                $mdm = Get-YtfRegistrySnapshot LocalMachine 'SOFTWARE\Microsoft\PolicyManager\current\device\DeliveryOptimization' 'DODownloadMode' $View
                if ($mdm.Exists) { $state | Add-Member -NotePropertyName Blocked -NotePropertyValue 'managed' -Force }
            }
            $state.KeyExists = $true
            $state | Add-Member -NotePropertyName Managed -NotePropertyValue $state.Exists
            return $state
        }
        Startup {
            $state = Get-YtfRegistrySnapshot CurrentUser $Rule.Key $Rule.ValueName Default
            if ($state.Exists) {
                if ($state.Kind -ne 'String' -or -not (Test-YtfStartupExecutable $Rule $state.Value)) {
                    $state | Add-Member -NotePropertyName Blocked -NotePropertyValue 'unrecognized-startup'
                } else { $state.Kind = 'StartupCommand' }
            }
            return $state
        }
        Power { return Get-YtfPowerSnapshot $Rule }
        Service { return Get-YtfSearchSnapshot }
        default { throw 'unknown-provider' }
    }
}

function Set-YtfAdapterState($Rule, $Snapshot, [string]$View, [bool]$Admin, [bool]$MachineAllowed) {
    if (-not (Test-YtfSnapshot $Rule $Snapshot)) { throw 'invalid-snapshot' }
    if ($Rule.Access -eq 'Administrator' -and (-not $Admin -or -not $MachineAllowed)) { throw 'requires-unmanaged-admin' }
    switch ($Rule.Provider) {
        UserRegistry {
            Set-YtfRegistrySnapshot CurrentUser $Rule.Key $Rule.ValueName Default $Snapshot
        }
        MachineRegistry {
            Set-YtfRegistrySnapshot LocalMachine $Rule.Key $Rule.ValueName $View $Snapshot -CreateKey
        }
        Startup {
            if ($Snapshot.Exists -and -not (Test-YtfStartupExecutable $Rule $Snapshot.Value)) { throw 'startup-signature-invalid' }
            Set-YtfRegistrySnapshot CurrentUser $Rule.Key $Rule.ValueName Default $Snapshot
        }
        Service {
            if ($Rule.Id -ne 'search-manual-hdd' -or -not $Snapshot.Exists) { throw 'unsupported-service' }
            $start = if ($Snapshot.Value -eq 'Manual') { 'demand' } else { 'delayed-auto' }
            $null = & (Join-Path ([Environment]::SystemDirectory) 'sc.exe') config WSearch 'start=' $start
            if ($LASTEXITCODE -ne 0) { throw 'service-configuration-failed' }
        }
        Power {
            $schemes = @(Get-YtfPowerIds (Invoke-YtfPowerCfg @('/list')))
            if (-not $Snapshot.Exists -or $Snapshot.Value -notin $schemes) { throw 'scheme-unavailable' }
            $null = Invoke-YtfPowerCfg @('/setactive', $Snapshot.Value)
        }
        default { throw 'unknown-provider' }
    }
}
