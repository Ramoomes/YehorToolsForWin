function Get-YtfDiagnosticProbe([string]$Name, [scriptblock]$Probe, $Problems) {
    try { & $Probe } catch {
        $Problems.Add([pscustomobject]@{ Module = $Name; Code = 'unavailable' })
    }
}

function Get-YtfMetrics($Problems, [int]$Samples = 3, $Inventory) {
    $cpu = New-Object 'System.Collections.Generic.List[double]'
    $disk = New-Object 'System.Collections.Generic.List[double]'
    $timer = [Diagnostics.Stopwatch]::StartNew()
    for ($i = 0; $i -lt $Samples; $i++) {
        if ($i -gt 0) { Start-Sleep -Milliseconds 1000 }
        $data = Get-YtfDiagnosticProbe 'cpu-load' {
            Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -OperationTimeoutSec 5 -ErrorAction Stop
        } $Problems
        if ($null -ne $data.PercentProcessorTime) { $cpu.Add([double]$data.PercentProcessorTime) }
        $data = Get-YtfDiagnosticProbe 'disk-load' {
            Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'" -OperationTimeoutSec 5 -ErrorAction Stop
        } $Problems
        if ($null -ne $data.DiskBytesPersec) { $disk.Add([double]$data.DiskBytesPersec) }
    }
    $os = Get-YtfDiagnosticProbe 'memory-load' { Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 5 -ErrorAction Stop } $Problems
    $processes = Get-YtfDiagnosticProbe 'process-count' { @(Get-Process -ErrorAction Stop).Count } $Problems
    if ($null -eq $Inventory) {
        $running = Get-YtfDiagnosticProbe 'service-count' {
            @(Get-CimInstance Win32_Service -Filter "State='Running'" -OperationTimeoutSec 5 -ErrorAction Stop).Count
        } $Problems
        $startupEntries = Get-YtfDiagnosticProbe 'startup-count' {
            @(Get-CimInstance Win32_StartupCommand -OperationTimeoutSec 5 -ErrorAction Stop).Count
        } $Problems
    } else {
        $running = $Inventory.RunningServices
        $startupEntries = $Inventory.StartupEntries
    }
    [pscustomobject]@{
        CpuPercent = if ($cpu.Count -eq $Samples) { [Math]::Round(($cpu | Measure-Object -Average).Average, 1) }
        DiskBytesPerSecond = if ($disk.Count -eq $Samples) { [Math]::Round(($disk | Measure-Object -Average).Average) }
        UsedRamMiB = if ($os.TotalVisibleMemorySize -gt 0 -and $null -ne $os.FreePhysicalMemory) {
            [Math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1024)
        }
        Processes = $processes
        RunningServices = $running
        StartupEntries = $startupEntries
        Samples = $Samples
        SampleIntervalMs = 1000
        ProbeDurationMs = $timer.ElapsedMilliseconds
    }
}

function Get-YtfRecommendation($Data) {
    $reasons = @()
    $disks = @($Data.PhysicalDisks | Where-Object { $_.IsSystemDisk })
    if ($disks.Count -eq 1 -and $disks[0].Media -eq 'HDD') { $reasons += 'Системный диск — HDD.' }
    if ($null -ne $Data.Metrics.UsedRamMiB -and $Data.TotalRamMiB -gt 0) {
        $free = $Data.TotalRamMiB - $Data.Metrics.UsedRamMiB
        if ($free -lt 1024 -and $free / $Data.TotalRamMiB -lt 0.25) { $reasons += 'Во время замера мало свободной оперативной памяти.' }
    }
    if ($null -ne $Data.Metrics.CpuPercent -and $Data.Metrics.CpuPercent -ge 70) {
        $reasons += 'Во время замера процессор был загружен.'
    }
    if ($Data.StartupAvailable -and $Data.Startup.Count -ge 10) { $reasons += 'Найдено не менее десяти записей автозагрузки.' }
    $preset = 'Standard'
    if ($reasons.Count -ge 2) { $preset = 'Lightweight' }
    if ($reasons.Count -ge 3 -and $disks.Count -eq 1 -and $disks[0].Media -eq 'HDD') { $preset = 'Legacy' }
    if ($reasons.Count -eq 0) { $reasons += 'Текущий замер не выявил факторов для более агрессивного профиля.' }
    [pscustomobject]@{ Preset = $preset; Reasons = $reasons }
}

function Get-YtfDiagnostics($Platform) {
    $problems = New-Object 'System.Collections.Generic.List[object]'
    Write-Progress -Activity 'Диагностика Windows' -Status 'Процессор, память, видеокарта' -PercentComplete 5
    try {
        $os = Get-YtfDiagnosticProbe 'os' { Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 8 -ErrorAction Stop } $problems
        $cpu = @(Get-YtfDiagnosticProbe 'cpu' {
            Get-CimInstance Win32_Processor -OperationTimeoutSec 8 -ErrorAction Stop |
                Select-Object Name, NumberOfCores, NumberOfLogicalProcessors
        } $problems)
        $gpu = @(Get-YtfDiagnosticProbe 'gpu' {
            Get-CimInstance Win32_VideoController -OperationTimeoutSec 8 -ErrorAction Stop |
                Select-Object Name, DriverVersion
        } $problems)
        Write-Progress -Activity 'Диагностика Windows' -Status 'Накопители и свободное место' -PercentComplete 25
        $volumes = @(Get-YtfDiagnosticProbe 'volumes' {
            Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -OperationTimeoutSec 8 -ErrorAction Stop |
                Select-Object DeviceID, Size, FreeSpace
        } $problems)
        $systemDisk = Get-YtfDiagnosticProbe 'system-disk-map' {
            if (-not $os.SystemDrive) { throw 'missing-system-drive' }
            $partition = @(Get-Partition -DriveLetter $os.SystemDrive.TrimEnd(':') -ErrorAction Stop)
            if ($partition.Count -ne 1) { throw 'ambiguous-partition' }
            $logicalDisk = Get-Disk -Number $partition[0].DiskNumber -ErrorAction Stop
            if (-not $logicalDisk.UniqueId) { throw 'missing-disk-id' }
            $logicalDisk.UniqueId
        } $problems
        $disks = @(Get-YtfDiagnosticProbe 'physical-disks' {
            Get-PhysicalDisk -ErrorAction Stop | ForEach-Object {
                [pscustomobject]@{
                    Name = $_.FriendlyName
                    Media = if ([string]$_.MediaType -in @('SSD', 'HDD', 'SCM')) { [string]$_.MediaType } else { 'Unknown' }
                    Bus = [string]$_.BusType
                    Health = [string]$_.HealthStatus
                    IsSystemDisk = [bool]($systemDisk -and $systemDisk -eq $_.UniqueId)
                }
            }
        } $problems)
        Write-Progress -Activity 'Диагностика Windows' -Status 'Службы, автозагрузка, питание' -PercentComplete 55
        $services = @(Get-YtfDiagnosticProbe 'services' {
            Get-CimInstance Win32_Service -OperationTimeoutSec 8 -ErrorAction Stop | Select-Object Name, State, StartMode
        } $problems)
        $startup = @(Get-YtfDiagnosticProbe 'startup' {
            Get-CimInstance Win32_StartupCommand -OperationTimeoutSec 8 -ErrorAction Stop | Select-Object Name
        } $problems)
        $startupAvailable = -not ($problems.ToArray().Module -contains 'startup')
        $page = @(Get-YtfDiagnosticProbe 'pagefile' {
            Get-CimInstance Win32_PageFileUsage -OperationTimeoutSec 8 -ErrorAction Stop |
                Select-Object AllocatedBaseSize, CurrentUsage, PeakUsage
        } $problems)
        $power = Get-YtfDiagnosticProbe 'power' {
            $result = & (Join-Path ([Environment]::SystemDirectory) 'powercfg.exe') /getactivescheme
            if ($LASTEXITCODE -ne 0) { throw 'powercfg-failed' }
            $result -join ' '
        } $problems
        $topProcesses = @(Get-YtfDiagnosticProbe 'top-processes' {
            Get-Process -ErrorAction Stop | Sort-Object WorkingSet64 -Descending | Select-Object -First 10 ProcessName,
                @{ Name = 'WorkingSetMiB'; Expression = { [Math]::Round($_.WorkingSet64 / 1MB) } }
        } $problems)
        $defender = Get-YtfDiagnosticProbe 'defender' {
            Get-MpComputerStatus -ErrorAction Stop | Select-Object AntivirusEnabled, RealTimeProtectionEnabled
        } $problems
        Write-Progress -Activity 'Диагностика Windows' -Status 'Замер CPU и диска' -PercentComplete 85
        $inventory = @{
            RunningServices = if (-not ($problems.ToArray().Module -contains 'services')) {
                @($services | Where-Object State -eq 'Running').Count
            }
            StartupEntries = if ($startupAvailable) { $startup.Count }
        }
        $metrics = Get-YtfMetrics $problems -Inventory $inventory
        $advice = @()
        $systemVolume = @($volumes | Where-Object DeviceID -eq $os.SystemDrive)
        if ($systemVolume.Count -eq 1 -and $null -ne $systemVolume[0].FreeSpace -and $systemVolume[0].FreeSpace -lt 10GB) {
            $advice += 'На системном диске меньше 10 ГБ. Проверьте штатную очистку и свободное место.'
        }
        if (@($disks | Where-Object { $_.Health -in @('Warning', 'Unhealthy') }).Count) {
            $advice += 'Накопитель сообщает о проблеме. Сохраните важные данные до интенсивного обслуживания.'
        }
        if (-not @($disks | Where-Object IsSystemDisk).Count) { $advice += 'Тип системного диска не удалось определить.' }
        if ($startupAvailable -and $startup.Count -ge 10) {
            $advice += 'Проверьте реально ненужные приложения в Параметры → Приложения → Автозагрузка.'
        }
        if ($page.Count -eq 0 -and -not ($problems.ToArray().Module -contains 'pagefile')) {
            $advice += 'Активный файл подкачки не обнаружен. Проверьте штатное автоматическое управление.'
        }
        $data = [pscustomobject]@{
            CapturedUtc = [DateTime]::UtcNow.ToString('o')
            Platform = $Platform
            Cpu = $cpu
            Gpu = $gpu
            TotalRamMiB = if ($os.TotalVisibleMemorySize -gt 0) { [Math]::Round($os.TotalVisibleMemorySize / 1024) }
            Volumes = $volumes
            PhysicalDisks = $disks
            Services = $services
            Startup = $startup
            StartupAvailable = $startupAvailable
            PageFiles = $page
            ActivePowerPlan = $power
            TopProcesses = $topProcesses
            Defender = $defender
            Metrics = $metrics
            Advice = $advice
            ProbeErrors = $problems.ToArray()
        }
        $data | Add-Member -NotePropertyName Recommendation -NotePropertyValue (Get-YtfRecommendation $data)
        return $data
    } finally { Write-Progress -Activity 'Диагностика Windows' -Completed }
}

function Compare-YtfMetrics($Before, $After) {
    $result = [ordered]@{}
    foreach ($name in @('CpuPercent', 'DiskBytesPerSecond', 'UsedRamMiB', 'Processes', 'RunningServices', 'StartupEntries', 'ProbeDurationMs')) {
        $left = $Before.$name
        $right = $After.$name
        $result[$name] = [pscustomobject]@{
            Before = $left
            After = $right
            Delta = if ($null -ne $left -and $null -ne $right) { [Math]::Round($right - $left, 1) }
            Evidence = if ($null -eq $left -or $null -eq $right) { 'unavailable' } else { 'observed' }
        }
    }
    return [pscustomobject]$result
}

function Get-YtfExtendedDiagnostics($Platform) {
    $problems = New-Object 'System.Collections.Generic.List[object]'
    Write-Progress -Activity 'Расширенная диагностика' -Status 'Планировщик заданий' -PercentComplete 15
    try {
        $scheduled = @(Get-YtfDiagnosticProbe 'scheduled-tasks' {
            Get-ScheduledTask -ErrorAction Stop | Select-Object TaskName, TaskPath, State
        } $problems)
        Write-Progress -Activity 'Расширенная диагностика' -Status 'Необязательные компоненты Windows' -PercentComplete 55
        $features = @(Get-YtfDiagnosticProbe 'optional-features' {
            Get-CimInstance Win32_OptionalFeature -OperationTimeoutSec 12 -ErrorAction Stop |
                Select-Object Name, Caption, InstallState
        } $problems)
        [pscustomobject]@{
            CapturedUtc = [DateTime]::UtcNow.ToString('o')
            Platform = $Platform
            ScheduledTasks = $scheduled
            Features = $features
            ProbeErrors = $problems.ToArray()
        }
    } finally { Write-Progress -Activity 'Расширенная диагностика' -Completed }
}
