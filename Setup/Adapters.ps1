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
                $value = switch ($kind) {
                    DWord { [int]$Snapshot.Value }
                    MultiString { ,([string[]]$Snapshot.Value) }
                    default { [string]$Snapshot.Value }
                }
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
    if ($Value.Length -gt 1024 -or $Value -notmatch '^"(?<file>[A-Za-z]:\\[^"\r\n]+)"(?: (?<flags>[^"\r\n]+))?$') { return }
    $file = $Matches.file
    $flags = [string]$Matches.flags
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

function Get-YtfBatteryState {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    $state = [Windows.Forms.SystemInformation]::PowerStatus
    if ($state.BatteryChargeStatus -eq 'Unknown' -or
        $state.BatteryChargeStatus.HasFlag([Windows.Forms.BatteryChargeStatus]::NoSystemBattery)) { return 'Unknown' }
    return [string]$state.PowerLineStatus
}

function Get-YtfPowerSnapshot($Rule) {
    $active = @(Get-YtfPowerIds (Invoke-YtfPowerCfg @('/getactivescheme')))
    if ($active.Count -ne 1) { throw 'powercfg-unrecognized-output' }
    $schemes = @(Get-YtfPowerIds (Invoke-YtfPowerCfg @('/list')))
    $result = [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = 'PowerScheme'; Value = $active[0]; Eligibility = $null }
    if ($Rule.StartingValue -notin $schemes -or $Rule.Target -notin $schemes) { $result.Eligibility = 'scheme-unavailable' }
    elseif ($active[0] -notin @($Rule.StartingValue, $Rule.Target)) { $result.Eligibility = 'different-scheme' }
    elseif ($active[0] -ne $Rule.Target -and ($Rule.BatteryOnly -or $Rule.ExternalPowerOnly)) {
        $power = Get-YtfBatteryState
        if ($Rule.BatteryOnly -and $power -ne 'Offline') { $result.Eligibility = 'not-on-battery' }
        if ($Rule.ExternalPowerOnly -and $power -ne 'Online') { $result.Eligibility = 'not-on-laptop-ac' }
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

function Get-YtfServiceArguments($Rule, [string]$Mode) {
    if ($Rule.ServiceName -notin @('WSearch','SysMain') -or $Mode -notin (@($Rule.StartingValue) + @($Rule.Target))) {
        throw 'unsupported-service-mode'
    }
    $setting = switch ($Mode) {
        Manual { 'demand' }
        DelayedAuto { 'delayed-auto' }
        Automatic { 'auto' }
        default { throw 'unsupported-start-mode' }
    }
    @('config', $Rule.ServiceName, 'start=', $setting)
}

function Get-YtfServiceSnapshot($Rule) {
    if ($Rule.ServiceName -notin @('WSearch','SysMain')) { throw 'unsupported-service' }
    $name = $Rule.ServiceName
    $service = Get-Service -Name $name -ErrorAction SilentlyContinue
    if (-not $service) { return [pscustomobject]@{ Blocked = 'service-unavailable' } }
    $delay = Get-YtfRegistrySnapshot LocalMachine "SYSTEM\CurrentControlSet\Services\$name" 'DelayedAutoStart' (Get-YtfNativeView)
    $mode = Resolve-YtfSearchMode ([string]$service.StartType) $delay
    if ($name -eq 'SysMain' -and -not $mode -and $service.StartType -eq 'Automatic' -and
        (-not $delay.Exists -or ($delay.Kind -eq 'DWord' -and $delay.Value -eq 0))) { $mode = 'Automatic' }
    if (-not $mode) { return [pscustomobject]@{ Blocked = 'service-mode-unrecognized' } }
    $result = [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = 'ServiceMode'; Value = $mode; Eligibility = $null }
    if ($mode -eq 'Manual') { return $result }
    if (@($service.DependentServices).Count) { $result.Eligibility = 'service-has-dependents'; return $result }
    $disk = Get-YtfSystemPhysicalDisk $env:SystemDrive
    if (-not $disk -or $disk.MediaType -ne 'HDD' -or $disk.HealthStatus -ne 'Healthy') {
        $result.Eligibility = 'no-healthy-system-hdd'
        return $result
    }
    $instance = Get-CimInstance Win32_Service -Filter "Name='$name' AND State='Running'" -OperationTimeoutSec 5 -ErrorAction Stop
    if (-not $instance.ProcessId) { $result.Eligibility = 'no-service-io-evidence'; return $result }
    $processId = [uint32]$instance.ProcessId
    if ($name -eq 'SysMain') {
        $shared = @(Get-CimInstance Win32_Service -Filter "State='Running' AND ProcessId=$processId" -OperationTimeoutSec 5 -ErrorAction Stop)
        if ($shared.Count -ne 1) { $result.Eligibility = 'service-shared-process'; return $result }
    }
    $counter = Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -Filter "IDProcess=$processId" -OperationTimeoutSec 5 -ErrorAction Stop
    if (($name -eq 'WSearch' -and $counter.Name -ne 'SearchIndexer') -or $counter.IOReadBytesPersec -lt 1MB) {
        $result.Eligibility = 'no-service-io-evidence'
    }
    return $result
}

function Get-YtfAdmxRule($Rule, [string]$PolicyRoot = (Join-Path $env:windir 'PolicyDefinitions')) {
    $file = Join-Path $PolicyRoot $Rule.PolicyFile
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $false }
    [xml]$policy = Get-Content -LiteralPath $file -Raw -ErrorAction Stop
    $node = @($policy.policyDefinitions.policies.policy | Where-Object { $_.name -ceq $Rule.PolicyName -and $_.key -ieq $Rule.Key -and $_.class -eq 'Machine' })
    if ($node.Count -ne 1) { return $false }
    if ($Rule.Kind -eq 'MultiString') {
        return (@($node[0].elements.ChildNodes | Where-Object { $_.LocalName -eq 'multiText' -and $_.valueName -ceq $Rule.ValueName }).Count -eq 1)
    }
    if ($node[0].valueName -ceq $Rule.ValueName) { return $true }
    return (@($node[0].elements.ChildNodes | Where-Object { $_.LocalName -eq 'decimal' -and $_.valueName -ceq $Rule.ValueName }).Count -eq 1)
}

function Get-YtfMachinePolicyBlock($Rule, [string]$View) {
    if ($Rule.Editions) {
        $edition = Get-YtfRegistrySnapshot LocalMachine 'SOFTWARE\Microsoft\Windows NT\CurrentVersion' 'EditionID' $View
        if ($edition.Value -notin $Rule.Editions) { return 'unsupported-edition' }
    }
    if ($Rule.PolicyFile -and -not (Get-YtfAdmxRule $Rule)) { return 'policy-contract-unavailable' }
    if ($Rule.RequiredPolicy) {
        $required = Get-YtfRegistrySnapshot LocalMachine $Rule.Key $Rule.RequiredPolicy $View
        if (-not $required.Exists -or $required.Kind -ne 'DWord' -or $required.Value -ne 1) { return 'requires-sleeping-tabs' }
    }
    if ($Rule.Application) {
        $recommendedKey = $Rule.Key + '\Recommended'
        foreach ($hive in @('CurrentUser','LocalMachine')) {
            if ((Get-YtfRegistrySnapshot $hive $recommendedKey $Rule.ValueName $View).Exists) { return 'managed' }
        }
    }
    if ($Rule.Id -eq 'store-news-weather-background') {
        foreach ($other in @('LetAppsRunInBackground','LetAppsRunInBackground_ForceAllowTheseApps','LetAppsRunInBackground_UserInControlOfTheseApps')) {
            if ((Get-YtfRegistrySnapshot LocalMachine $Rule.Key $other $View).Exists) { return 'managed' }
        }
        $installed = @(Get-AppxPackage -ErrorAction Stop | ForEach-Object PackageFamilyName)
        if (@($Rule.Target | Where-Object { $_ -notin $installed }).Count) { return 'application-unavailable' }
    }
    if ($Rule.Id -eq 'delivery-background-cap') {
        $timePolicy = Get-YtfRegistrySnapshot LocalMachine $Rule.Key 'DOSetHoursToLimitBackgroundDownloadBandwidth' $View
        if ($timePolicy.Exists) { return 'managed' }
    }
    return $null
}

function Get-YtfVisualSnapshot($Rule) {
    if (-not [Environment]::UserInteractive) { return [pscustomobject]@{ Blocked = 'session-unavailable' } }
    Initialize-YtfVisualApi
    $value = 0
    if (-not [YtfVisualNative]::Read([uint32]$Rule.Query, 0, [ref]$value, 0)) { throw 'visual-query-failed' }
    [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = 'VisualFlag'; Value = [int]($value -ne 0) }
}

function Initialize-YtfVisualApi {
    if ('YtfVisualNative' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class YtfVisualNative {
    [DllImport("user32.dll", EntryPoint="SystemParametersInfoW", SetLastError=true)]
    public static extern bool Read(uint action, uint parameter, ref int value, uint flags);
    [DllImport("user32.dll", EntryPoint="SystemParametersInfoW", SetLastError=true)]
    public static extern bool Write(uint action, uint parameter, IntPtr value, uint flags);
}
'@ -ErrorAction Stop
}

function Get-YtfDefenderPriority([string]$View) {
    $policy = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $View)
    try {
        $scan = $policy.OpenSubKey('SOFTWARE\Policies\Microsoft\Windows Defender\Scan')
        if ($scan) { try { if ($scan.ValueCount) { return [pscustomobject]@{ Blocked = 'managed' } } } finally { $scan.Dispose() } }
    } finally { $policy.Dispose() }
    $status = Get-MpComputerStatus -ErrorAction Stop
    if (-not $status.AntivirusEnabled -or -not $status.RealTimeProtectionEnabled) {
        return [pscustomobject]@{ Blocked = 'defender-unavailable' }
    }
    $preference = Get-MpPreference -ErrorAction Stop
    if ($preference.EnableLowCpuPriority -isnot [bool] -or -not (Get-Command Set-MpPreference -ErrorAction Stop).Parameters.ContainsKey('EnableLowCpuPriority')) {
        return [pscustomobject]@{ Blocked = 'defender-unavailable' }
    }
    [pscustomobject]@{ KeyExists = $true; Exists = $true; Kind = 'DefenderPriority'; Value = [int]$preference.EnableLowCpuPriority }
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
            $blocked = Get-YtfMachinePolicyBlock $Rule $View
            if ($blocked -eq 'managed') { $state | Add-Member -NotePropertyName Blocked -NotePropertyValue $blocked }
            elseif ($blocked) { $state | Add-Member -NotePropertyName Eligibility -NotePropertyValue $blocked }
            if ($Rule.Application -and (Get-YtfBrowserMajor $Rule.Application) -lt $Rule.MinVersion) {
                $state | Add-Member -NotePropertyName Eligibility -NotePropertyValue 'application-unavailable' -Force
            }
            if ($Rule.RequireBattery -and (Get-YtfBatteryState) -notin 'Online','Offline') {
                $state | Add-Member -NotePropertyName Eligibility -NotePropertyValue 'battery-unavailable' -Force
            }
            $user = Get-YtfRegistrySnapshot CurrentUser $Rule.Key $Rule.ValueName $View
            if ($user.Exists) { $state | Add-Member -NotePropertyName Blocked -NotePropertyValue 'managed' -Force }
            $area = if ($Rule.Id -eq 'delivery-no-peers') { 'DeliveryOptimization' } else { $Rule.MdmArea }
            $mdmName = if ($Rule.Id -eq 'delivery-no-peers') { 'DODownloadMode' } else { $Rule.MdmValue }
            if ($area -and $mdmName) {
                $mdm = Get-YtfRegistrySnapshot LocalMachine "SOFTWARE\Microsoft\PolicyManager\current\device\$area" $mdmName $View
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
        Service { return Get-YtfServiceSnapshot $Rule }
        Visual { return Get-YtfVisualSnapshot $Rule }
        Task { return Get-YtfTaskSnapshot $Rule }
        StartupFolder { return Get-YtfShortcutSnapshot $Rule }
        Defender { return Get-YtfDefenderPriority $View }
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
            if (-not $Snapshot.Exists) { throw 'unsupported-service' }
            $arguments = @(Get-YtfServiceArguments $Rule $Snapshot.Value)
            $null = & (Join-Path ([Environment]::SystemDirectory) 'sc.exe') @arguments
            if ($LASTEXITCODE -ne 0) { throw 'service-configuration-failed' }
        }
        Task { Set-YtfTaskSnapshot $Rule $Snapshot }
        StartupFolder { Set-YtfShortcutSnapshot $Rule $Snapshot }
        Visual {
            if (-not $Snapshot.Exists -or -not [Environment]::UserInteractive) { throw 'visual-session-unavailable' }
            Initialize-YtfVisualApi
            if (-not [YtfVisualNative]::Write([uint32]$Rule.Set, 0, [IntPtr]([int]$Snapshot.Value), 3)) { throw 'visual-write-failed' }
        }
        Defender {
            if (-not $Snapshot.Exists -or (Get-YtfDefenderPriority $View).Blocked) { throw 'defender-unavailable' }
            Set-MpPreference -EnableLowCpuPriority ([bool]$Snapshot.Value) -ErrorAction Stop
        }
        Power {
            $schemes = @(Get-YtfPowerIds (Invoke-YtfPowerCfg @('/list')))
            if (-not $Snapshot.Exists -or $Snapshot.Value -notin $schemes) { throw 'scheme-unavailable' }
            $null = Invoke-YtfPowerCfg @('/setactive', $Snapshot.Value)
        }
        default { throw 'unknown-provider' }
    }
}
