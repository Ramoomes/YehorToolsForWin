function Resolve-YtfPlatform($OperatingSystem, [string]$NativeArchitecture, [int]$CpuArchitecture = -1) {
    $build = 0
    $null = [int]::TryParse([string]$OperatingSystem.BuildNumber, [ref]$build)
    $arch = switch ($NativeArchitecture) {
        AMD64 { 'x64' }
        x86 { 'x86' }
        default { 'unsupported' }
    }
    if (($arch -eq 'x64' -and $CpuArchitecture -ne 9) -or ($arch -eq 'x86' -and $CpuArchitecture -notin @(0,9))) {
        $arch = 'unsupported'
    }
    $family = 'Other'
    if ($OperatingSystem.Version -like '10.0.*' -and $OperatingSystem.ProductType -eq 1) {
        if ($build -ge 22000) { $family = 'Windows11' }
        elseif ($build -ge 10240) { $family = 'Windows10' }
    } elseif ($OperatingSystem.Version -like '6.1.*' -and $OperatingSystem.ProductType -eq 1) {
        $family = 'Windows7'
    }
    [pscustomobject]@{
        Family = $family
        Supported = ($family -eq 'Windows10' -and $arch -in @('x86', 'x64'))
        Architecture = $arch
        Build = $build
        Version = [string]$OperatingSystem.Version
        Name = [string]$OperatingSystem.Caption
        ProcessBits = [IntPtr]::Size * 8
    }
}

function Get-YtfPlatform {
    param($OperatingSystem)
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw 'YehorSetup запускается на Windows 10. Для Linux доступны только внутренние тесты.'
    }
    if (-not $OperatingSystem) {
        $OperatingSystem = Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 8 -ErrorAction Stop
    }
    $native = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $architecture = -1
    $cpus = @(Get-CimInstance Win32_Processor -Property Architecture -OperationTimeoutSec 8 -ErrorAction Stop)
    if ($cpus.Count -and $null -ne $cpus[0].Architecture) { $architecture = [int]$cpus[0].Architecture }
    Resolve-YtfPlatform $OperatingSystem $native $architecture
}

function Get-YtfOwner {
    $view = if ([Environment]::Is64BitOperatingSystem) { 'Registry64' } else { 'Registry32' }
    $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view)
    try {
        $key = $machine.OpenSubKey('SOFTWARE\Microsoft\Cryptography')
        if (-not $key) { throw 'Не удалось определить локальную установку Windows.' }
        try { $machineId = [guid]$key.GetValue('MachineGuid') } finally { $key.Dispose() }
    } finally { $machine.Dispose() }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try { return "$machineId/$($identity.User.Value)" } finally { $identity.Dispose() }
}

function Test-YtfGameDvrPolicy {
    foreach ($hive in @([Microsoft.Win32.Registry]::CurrentUser, [Microsoft.Win32.Registry]::LocalMachine)) {
        $policy = $hive.OpenSubKey('SOFTWARE\Policies\Microsoft\Windows\GameDVR')
        if ($policy) {
            try {
                if ('AllowGameDVR' -in $policy.GetValueNames()) { return $true }
            } finally { $policy.Dispose() }
        }
    }
    return $false
}

function New-YtfRegistryAdapter {
    @{
        Read = {
            param($Rule)
            $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Rule.Key)
            if (-not $key) { return [pscustomobject]@{ KeyExists = $false; Exists = $false; Kind = $null; Value = $null } }
            try {
                $exists = $Rule.ValueName -in $key.GetValueNames()
                $kind = if ($exists) { [string]$key.GetValueKind($Rule.ValueName) }
                $value = if ($exists) { $key.GetValue($Rule.ValueName, $null, 'DoNotExpandEnvironmentNames') }
                $managed = $Rule.Id -eq 'game-background-recording' -and (Test-YtfGameDvrPolicy)
                [pscustomobject]@{ KeyExists = $true; Exists = $exists; Kind = $kind; Value = $value; Managed = $managed }
            } finally { $key.Dispose() }
        }
        Write = {
            param($Rule, $Snapshot)
            if (-not (Test-YtfSnapshot $Rule $Snapshot)) { throw 'invalid-snapshot' }
            $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Rule.Key, $true)
            if (-not $key) { throw 'registry-key-missing' }
            try {
                if ($Snapshot.Exists) {
                    $value = if ($Rule.Kind -eq 'DWord') { [int]$Snapshot.Value } else { [string]$Snapshot.Value }
                    $key.SetValue($Rule.ValueName, $value, [Microsoft.Win32.RegistryValueKind]$Rule.Kind)
                } else {
                    $key.DeleteValue($Rule.ValueName, $false)
                }
            } finally { $key.Dispose() }
        }
    }
}
