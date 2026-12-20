function Get-YtfDiagnosticProbe([string]$Name, [scriptblock]$Probe, $Problems) {
    try { & $Probe } catch {
        $Problems.Add([pscustomobject]@{ Module = $Name; Code = 'unavailable' })
    }
}

function Get-YtfMetrics($Problems, [int]$Samples = 3, $Inventory) {
    $cpu = New-Object 'System.Collections.Generic.List[double]'
    $cpuBusy = 0
    $disk = New-Object 'System.Collections.Generic.List[double]'
    $memory = New-Object 'System.Collections.Generic.List[object]'
    $timer = [Diagnostics.Stopwatch]::StartNew()
    for ($i = 0; $i -lt $Samples; $i++) {
        if ($i -gt 0) { Start-Sleep -Milliseconds 1000 }
        $data = Get-YtfDiagnosticProbe 'cpu-load' {
            Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -OperationTimeoutSec 5 -ErrorAction Stop
        } $Problems
        $load = $null
        if ($null -ne $data.PercentProcessorTime) { $load = $data.PercentProcessorTime -as [double] }
        if ($null -ne $load -and $load -ge 0 -and $load -le 100) {
            $cpu.Add($load)
            if ($load -ge 55) { $cpuBusy++ }
        }
        $data = Get-YtfDiagnosticProbe 'disk-load' {
            Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'" -OperationTimeoutSec 5 -ErrorAction Stop
        } $Problems
        if ($null -ne $data.DiskBytesPersec) { $disk.Add([double]$data.DiskBytesPersec) }
        $data = Get-YtfDiagnosticProbe 'commit-load' {
            Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -OperationTimeoutSec 5 -ErrorAction Stop
        } $Problems
        if ($data -and $data.CommitLimit -gt 0) { $memory.Add($data) }
    }
    $os = if ($Inventory -and $Inventory.OperatingSystem) { $Inventory.OperatingSystem } else {
        Get-YtfDiagnosticProbe 'memory-load' { Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 5 -ErrorAction Stop } $Problems
    }
    if ($null -eq $Inventory) {
        $snapshot = @(Get-YtfDiagnosticProbe 'process-count' { Get-Process -ErrorAction Stop } $Problems)
        $processes = if ($snapshot.Count) { $snapshot.Count }
        $knownBackground = if ($snapshot.Count) { [int]((Get-YtfBackgroundApps $snapshot | Where-Object BackgroundOnly | Measure-Object Processes -Sum).Sum) }
        $running = Get-YtfDiagnosticProbe 'service-count' {
            @(Get-CimInstance Win32_Service -Filter "State='Running'" -OperationTimeoutSec 5 -ErrorAction Stop).Count
        } $Problems
        $startupEntries = Get-YtfDiagnosticProbe 'startup-count' {
            @(Get-CimInstance Win32_StartupCommand -OperationTimeoutSec 5 -ErrorAction Stop).Count
        } $Problems
        $pageUsed = Get-YtfDiagnosticProbe 'pagefile-load' {
            $pages = @(Get-CimInstance Win32_PageFileUsage -Property CurrentUsage -OperationTimeoutSec 5 -ErrorAction Stop)
            [int](($pages | Measure-Object CurrentUsage -Sum).Sum)
        } $Problems
        $freeBytes = if ($os.SystemDrive -match '^[A-Za-z]:$') {
            Get-YtfDiagnosticProbe 'free-space' {
                (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($os.SystemDrive)'" -Property FreeSpace -OperationTimeoutSec 5 -ErrorAction Stop).FreeSpace
            } $Problems
        }
    } else {
        $processes = $Inventory.ProcessCount
        $knownBackground = $Inventory.KnownBackgroundProcesses
        $running = $Inventory.RunningServices
        $startupEntries = $Inventory.StartupEntries
        $pageUsed = $Inventory.PageFileUsedMiB
        $freeBytes = $Inventory.SystemFreeBytes
    }
    [pscustomobject]@{
        CpuPercent = $(if ($cpu.Count) { [Math]::Round(($cpu | Measure-Object -Average).Average, 1) })
        CpuSampleCount = $cpu.Count
        CpuBusySamples = $cpuBusy
        CpuSampleSource = $(if ($cpu.Count) { 'cim-processor-total' })
        DiskBytesPerSecond = $(if ($disk.Count -eq $Samples) { [Math]::Round(($disk | Measure-Object -Average).Average) })
        UsedRamMiB = $(if ($os.TotalVisibleMemorySize -gt 0 -and $null -ne $os.FreePhysicalMemory) {
            [Math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1024)
        })
        AvailableRamMiB = $(if ($memory.Count -eq $Samples) { [Math]::Round(($memory | Measure-Object AvailableMBytes -Average).Average) })
        CommittedMiB = $(if ($memory.Count -eq $Samples) { [Math]::Round(($memory | Measure-Object CommittedBytes -Average).Average / 1MB) })
        CommitLimitMiB = $(if ($memory.Count -eq $Samples) { [Math]::Round(($memory | Measure-Object CommitLimit -Minimum).Minimum / 1MB) })
        PageInputPerSecond = $(if ($memory.Count -eq $Samples) { [Math]::Round(($memory | Measure-Object PagesInputPersec -Average).Average, 1) })
        Processes = $processes
        RunningServices = $running
        StartupEntries = $startupEntries
        KnownBackgroundProcesses = $knownBackground
        PageFileUsedMiB = $pageUsed
        SystemFreeBytes = $freeBytes
        Samples = $Samples
        MemorySampleCount = $memory.Count
        SampleIntervalMs = 1000
        ProbeDurationMs = $timer.ElapsedMilliseconds
    }
}

function Get-YtfRecommendation($Data, [string]$Purpose = 'General') {
    $reasons = @()
    $score = 0
    $metrics = $Data.Metrics
    $disks = @($Data.PhysicalDisks | Where-Object { $_.IsSystemDisk })
    $bottlenecks = [ordered]@{ CPU = 'unknown'; Memory = 'unknown'; Disk = 'unknown'; Startup = 'unknown'; SystemSpace = 'unknown' }
    $hdd = $disks.Count -eq 1 -and $disks[0].Media -eq 'HDD' -and $disks[0].Bus -ne 'NVMe'
    if ($hdd) { $score++; $reasons += 'Системный накопитель — HDD.' }
    elseif ($disks.Count -eq 1 -and $disks[0].Bus -eq 'NVMe') { $reasons += 'Системный накопитель — NVMe.' }
    elseif ($disks.Count -eq 1 -and $disks[0].Media -eq 'SSD') { $reasons += 'Системный накопитель — SSD.' }
    else { $reasons += 'Тип системного накопителя не определён.' }

    $threads = ($Data.Cpu | Measure-Object NumberOfLogicalProcessors -Sum -ErrorAction SilentlyContinue).Sum
    if ($threads -gt 0 -and $threads -le 4) { $score++; $reasons += "У процессора до четырёх логических потоков ($threads)." }
    $lowRam = $Data.TotalRamMiB -gt 0 -and $Data.TotalRamMiB -le 4500
    if ($lowRam) { $score++; $reasons += 'Компьютер располагает примерно 4 ГиБ ОЗУ или меньше.' }

    if ($null -ne $metrics.CpuPercent) {
        $repeatedCpuLoad = $metrics.CpuBusySamples -ge 2 -and $metrics.CpuBusySamples * 2 -ge $metrics.CpuSampleCount
        if ($metrics.CpuPercent -ge 55) {
            $bottlenecks.CPU = $(if ($repeatedCpuLoad) { 'repeated-in-sample' } else { 'busy-when-sampled' })
            $reasons += 'Во время замера CPU был занят. Для подтверждения повторите диагностику в обычном режиме работы.'
        } else { $bottlenecks.CPU = 'within-sample' }
    } else { $reasons += 'Нагрузка CPU недоступна; оценка использует известные характеристики.' }

    $free = if ($null -ne $metrics.AvailableRamMiB) { $metrics.AvailableRamMiB }
        elseif ($null -ne $metrics.UsedRamMiB -and $Data.TotalRamMiB -gt 0) { $Data.TotalRamMiB - $metrics.UsedRamMiB }
    $memoryPressure = ($Data.TotalRamMiB -gt 0 -and $null -ne $free -and
        (($free -lt 1024 -and $free / $Data.TotalRamMiB -lt 0.25) -or ($free -lt 2048 -and $free / $Data.TotalRamMiB -lt 0.12))) -or
        ($metrics.CommitLimitMiB -gt 0 -and $metrics.CommittedMiB / $metrics.CommitLimitMiB -ge 0.8)
    if ($memoryPressure) {
        $bottlenecks.Memory = 'pressure'
        $reasons += 'Доступной памяти мало или выделенная память близка к пределу. Проверьте нагрузку фоновых приложений.'
    } elseif ($null -ne $free -or $metrics.CommitLimitMiB -gt 0) { $bottlenecks.Memory = 'within-sample' }
    if ($Data.StartupAvailable) { $bottlenecks.Startup = $(if ($Data.Startup.Count -ge 10) { 'many-entries' } else { 'within-heuristic' }) }
    if ($bottlenecks.Startup -eq 'many-entries') { $reasons += 'В автозагрузке не менее десяти записей. Проверьте, какие программы нужны после входа.' }

    $storagePressure = $hdd -and $null -ne $metrics.DiskBytesPerSecond -and $metrics.DiskBytesPerSecond -ge 3MB
    $diskWarning = @($disks | Where-Object Health -in @('Warning','Unhealthy')).Count -gt 0
    if ($diskWarning) {
        $bottlenecks.Disk = 'reported-health-issue'
        $reasons += 'Диск сообщает о проблеме. Интенсивное обслуживание исключается.'
    } elseif ($storagePressure) {
        $bottlenecks.Disk = 'busy-hdd-when-sampled'
        $reasons += 'Во время замера HDD был занят. Проверьте источник дисковой активности.'
    } elseif ($null -ne $metrics.DiskBytesPerSecond) { $bottlenecks.Disk = 'measured' }
    if ($null -ne $metrics.SystemFreeBytes) {
        $bottlenecks.SystemSpace = 'measured'
        if ($metrics.SystemFreeBytes -lt 10GB) {
            $bottlenecks.SystemSpace = 'low-free-space'
            $reasons += 'На системном диске меньше 10 ГиБ. Проверьте свободное место перед установкой программ.'
        }
    }
    if ($Data.ComputerType -eq 'Mobile') { $reasons += 'Обнаружен ноутбук. Рекомендации по питанию зависят от батареи.' }

    $preset = 'Standard'
    if ($score -ge 2 -or $lowRam) { $preset = 'Lightweight' }
    $lowCapacityHdd = $hdd -and $Data.TotalRamMiB -ge 1500 -and $Data.TotalRamMiB -le 8500
    if ($lowCapacityHdd -and -not $diskWarning -and ($memoryPressure -or $storagePressure)) { $preset = 'Legacy' }
    if ($preset -eq 'Standard') { $reasons += 'По характеристикам подходит Standard. Проблемы текущей нагрузки показаны отдельно.' }
    $work = switch ($Purpose) {
        Office { 'Office сохраняет уведомления, синхронизацию и быстрый поиск.' }
        Media { 'Media сохраняет воспроизведение и нужные для него приложения.' }
        Gaming { 'Gaming сохраняет запуск игровых клиентов и отдельно рассматривает запись и оверлеи.' }
        default { 'General учитывает текущие задачи без предположений о назначении отдельных программ.' }
    }
    [pscustomobject]@{ Preset = $preset; Reasons = $reasons + $work; Score = $score; Pressure = $memoryPressure; DiskWarning = $diskWarning; Bottlenecks = [pscustomobject]$bottlenecks; Confidence = 'heuristic' }
}

function Get-YtfSystemPhysicalDisk([string]$SystemDrive) {
    if (-not $SystemDrive -or $SystemDrive -notmatch '^[A-Za-z]:$') { return }
    $partitions = @(Get-Partition -DriveLetter $SystemDrive.TrimEnd(':') -ErrorAction Stop)
    if ($partitions.Count -ne 1) { return }
    $disk = Get-Disk -Number $partitions[0].DiskNumber -ErrorAction Stop
    if (-not $disk.UniqueId) { return }
    $match = @(Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.UniqueId -eq $disk.UniqueId })
    if ($match.Count -eq 1) { $match[0] }
}

function Get-YtfDiagnostics($Platform, [string]$Purpose = 'General') {
    $problems = New-Object 'System.Collections.Generic.List[object]'
    Write-Progress -Activity 'Диагностика Windows' -Status 'Процессор, память, видеокарта' -PercentComplete 5
    try {
        $os = Get-YtfDiagnosticProbe 'os' { Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 8 -ErrorAction Stop } $problems
        $cpu = @(Get-YtfDiagnosticProbe 'cpu' {
            Get-CimInstance Win32_Processor -OperationTimeoutSec 8 -ErrorAction Stop |
                Select-Object Name, NumberOfCores, NumberOfLogicalProcessors, MaxClockSpeed
        } $problems)
        $computerType = Get-YtfDiagnosticProbe 'computer-type' {
            $computer = Get-CimInstance Win32_ComputerSystem -Property PCSystemType -OperationTimeoutSec 5 -ErrorAction Stop
            switch ($computer.PCSystemType) { 1 { 'Desktop' }; 2 { 'Mobile' }; 3 { 'Workstation' }; default { 'Unknown' } }
        } $problems
        $gpu = @(Get-YtfDiagnosticProbe 'gpu' {
            Get-CimInstance Win32_VideoController -OperationTimeoutSec 8 -ErrorAction Stop |
                Select-Object Name, DriverVersion, PNPDeviceID, ConfigManagerErrorCode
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
                    Media = $(if ([string]$_.MediaType -in @('SSD', 'HDD', 'SCM')) { [string]$_.MediaType } else { 'Unknown' })
                    Bus = [string]$_.BusType
                    Health = [string]$_.HealthStatus
                    IsSystemDisk = [bool]($systemDisk -and $systemDisk -eq $_.UniqueId)
                }
            }
        } $problems)
        Write-Progress -Activity 'Диагностика Windows' -Status 'Службы, автозагрузка, питание' -PercentComplete 55
        $services = @(Get-YtfDiagnosticProbe 'services' {
            Get-CimInstance Win32_Service -OperationTimeoutSec 8 -ErrorAction Stop | Select-Object Name, State, StartMode, ProcessId
        } $problems)
        $startup = @(Get-YtfDiagnosticProbe 'startup' {
            Get-CimInstance Win32_StartupCommand -OperationTimeoutSec 8 -ErrorAction Stop | Select-Object Name, Location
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
        $processSnapshot = @(Get-YtfDiagnosticProbe 'process-list' { Get-Process -ErrorAction Stop } $problems)
        $topProcesses = @(Get-YtfDiagnosticProbe 'top-processes' {
            $processSnapshot | Sort-Object WorkingSet64 -Descending | Select-Object -First 10 ProcessName,
                @{ Name = 'WorkingSetMiB'; Expression = { [Math]::Round($_.WorkingSet64 / 1MB) } }
        } $problems)
        $browserBackground = @(Get-YtfDiagnosticProbe 'known-background-apps' {
            Get-YtfBackgroundApps $processSnapshot
        } $problems)
        $defender = Get-YtfDiagnosticProbe 'defender' {
            Get-MpComputerStatus -ErrorAction Stop | Select-Object AntivirusEnabled, RealTimeProtectionEnabled
        } $problems
        Write-Progress -Activity 'Диагностика Windows' -Status 'Замер CPU и диска' -PercentComplete 85
        $systemVolume = @($volumes | Where-Object DeviceID -eq $os.SystemDrive)
        $restart = Get-YtfDiagnosticProbe 'restart' { Get-YtfRestartEvidence } $problems
        $inventory = @{
            OperatingSystem = $os
            ProcessCount = $(if ($processSnapshot.Count) { $processSnapshot.Count })
            KnownBackgroundProcesses = $(if ($processSnapshot.Count -and $problems.ToArray().Module -notcontains 'known-background-apps') {
                [int](($browserBackground | Where-Object BackgroundOnly | Measure-Object Processes -Sum).Sum)
            })
            PageFileUsedMiB = $(if ($problems.ToArray().Module -notcontains 'pagefile') { [int](($page | Measure-Object CurrentUsage -Sum).Sum) })
            SystemFreeBytes = $(if ($systemVolume.Count -eq 1) { $systemVolume[0].FreeSpace })
            RunningServices = $(if (-not ($problems.ToArray().Module -contains 'services')) {
                @($services | Where-Object State -eq 'Running').Count
            })
            StartupEntries = $(if ($startupAvailable) { $startup.Count })
        }
        $metrics = Get-YtfMetrics $problems -Inventory $inventory
        $findings = @()
        if ($systemVolume.Count -eq 1 -and $null -ne $systemVolume[0].FreeSpace -and $systemVolume[0].FreeSpace -lt 10GB) {
            $findings += New-YtfFinding 'system-space' 'На системном диске меньше 10 ГБ. Проверьте штатную очистку и свободное место.'
        }
        if (@($disks | Where-Object { $_.Health -in @('Warning', 'Unhealthy') }).Count) {
            $findings += New-YtfFinding 'disk-health' 'Накопитель сообщает о проблеме. Сохраните важные данные до интенсивного обслуживания.'
        }
        if (-not @($disks | Where-Object IsSystemDisk).Count) { $findings += New-YtfFinding 'disk-unknown' 'Тип системного диска не удалось определить.' }
        if ($startupAvailable -and $startup.Count -ge 10) {
            $findings += New-YtfFinding 'startup-density' 'Проверьте реально ненужные приложения в Параметры → Приложения → Автозагрузка.'
        }
        if ($page.Count -eq 0 -and -not ($problems.ToArray().Module -contains 'pagefile')) {
            $findings += New-YtfFinding 'pagefile-missing' 'Активный файл подкачки не обнаружен. Проверьте штатное автоматическое управление.'
        }
        $findings += @(Get-YtfPressureFindings $metrics)
        if (@($browserBackground | Where-Object BackgroundOnly).Count) {
            $findings += New-YtfFinding 'browser-background' 'Найден браузер без видимого окна. Сверьте процессы после закрытия окон и проверьте фоновые разрешения.'
        }
        if (@($browserBackground | Where-Object Overlay).Count) {
            $findings += New-YtfFinding 'active-overlays' 'Обнаружены процессы игровых оверлеев. Сверьте FPS и задержки со своими обычными настройками.'
        }
        if ($metrics.PageInputPerSecond -ge 20 -and $metrics.AvailableRamMiB -lt 1024 -and $null -ne $metrics.AvailableRamMiB) {
            $findings += New-YtfFinding 'low-available-ram' 'Доступной оперативной памяти мало, а чтение страниц повышено. Проверьте рабочие наборы приложений.'
        }
        $findings += @(Get-YtfHealthFindings $restart $gpu (Get-YtfPowerIds $power | Select-Object -First 1) $Purpose $metrics)
        $data = [pscustomobject]@{
            CapturedUtc = [DateTime]::UtcNow.ToString('o')
            Platform = $Platform
            Cpu = $cpu
            ComputerType = $computerType
            PurposeHint = Get-YtfPurposeHint @($topProcesses.ProcessName)
            Restart = $restart
            GraphicsEvidence = Get-YtfGraphicsEvidence $gpu
            Gpu = $gpu
            TotalRamMiB = $(if ($os.TotalVisibleMemorySize -gt 0) { [Math]::Round($os.TotalVisibleMemorySize / 1024) })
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
            BackgroundApps = $browserBackground
            Findings = $findings
            Advice = @($findings | ForEach-Object Message)
            ProbeErrors = $problems.ToArray()
        }
        $data | Add-Member -NotePropertyName Recommendation -NotePropertyValue (Get-YtfRecommendation $data $Purpose)
        return $data
    } finally { Write-Progress -Activity 'Диагностика Windows' -Completed }
}

function Compare-YtfMetrics($Before, $After) {
    $result = [ordered]@{}
    foreach ($name in @('CpuPercent', 'DiskBytesPerSecond', 'UsedRamMiB', 'AvailableRamMiB', 'CommittedMiB', 'CommitLimitMiB', 'PageInputPerSecond', 'Processes', 'RunningServices', 'StartupEntries', 'PageFileUsedMiB', 'KnownBackgroundProcesses', 'SystemFreeBytes', 'ProbeDurationMs')) {
        $left = $Before.$name
        $right = $After.$name
        $partialCpu = $name -eq 'CpuPercent' -and (
            ($Before.Samples -gt 0 -and $null -ne $Before.CpuSampleCount -and $Before.CpuSampleCount -lt $Before.Samples) -or
            ($After.Samples -gt 0 -and $null -ne $After.CpuSampleCount -and $After.CpuSampleCount -lt $After.Samples)
        )
        $result[$name] = [pscustomobject]@{
            Before = $left
            After = $right
            Delta = $(if ($null -ne $left -and $null -ne $right) { [Math]::Round($right - $left, 1) })
            Evidence = $(if ($null -eq $left -or $null -eq $right) { 'unavailable' } elseif ($partialCpu) { 'partial-sample' } else { 'observed' })
        }
    }
    return [pscustomobject]$result
}

function Get-YtfExtendedDiagnostics($Platform, [switch]$ComponentHealth, [switch]$UpdateHealth) {
    $problems = New-Object 'System.Collections.Generic.List[object]'
    Write-Progress -Activity 'Расширенная диагностика' -Status 'Планировщик заданий' -PercentComplete 15
    try {
        $scheduled = @(Get-YtfDiagnosticProbe 'scheduled-tasks' {
            Get-ScheduledTask -ErrorAction Stop | Select-Object TaskName, TaskPath, State,
                @{ Name = 'Enabled'; Expression = { $_.Settings.Enabled } },
                @{ Name = 'ThirdPartyCandidate'; Expression = { $_.TaskPath -notlike '\Microsoft\Windows\*' } }
        } $problems)
        Write-Progress -Activity 'Расширенная диагностика' -Status 'Необязательные компоненты Windows' -PercentComplete 55
        $features = @(Get-YtfDiagnosticProbe 'optional-features' {
            Get-CimInstance Win32_OptionalFeature -OperationTimeoutSec 12 -ErrorAction Stop |
                Select-Object Name, Caption, InstallState
        } $problems)
        Write-Progress -Activity 'Расширенная диагностика' -Status 'Автозагрузка, ввод-вывод и временные файлы' -PercentComplete 70
        $startup = @(Get-YtfDiagnosticProbe 'startup-sources' { Get-YtfStartupSources } $problems)
        $io = Get-YtfDiagnosticProbe 'per-process-io' { Get-YtfIoSnapshot } $problems
        $storage = @(Get-YtfDiagnosticProbe 'storage-reliability' {
            Get-PhysicalDisk -ErrorAction Stop | Select-Object -First 6 | ForEach-Object {
                $disk = $_
                Get-YtfDiagnosticProbe 'storage-device-health' {
                    $counters = $disk | Get-StorageReliabilityCounter -ErrorAction Stop
                    [pscustomobject]@{
                        Device = $disk.FriendlyName; Media = $disk.MediaType; Bus = $disk.BusType
                        Health = $disk.HealthStatus; TemperatureC = $counters.Temperature
                        Wear = $counters.Wear; ReadErrorsUncorrected = $counters.ReadErrorsUncorrected
                        WriteErrorsUncorrected = $counters.WriteErrorsUncorrected
                    }
                } $problems
            }
        } $problems)
        $preview = Get-YtfDiagnosticProbe 'temporary-files-preview' {
            Get-YtfTempPreview (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp')
        } $problems
        $delivery = Get-YtfDiagnosticProbe 'delivery-optimization' {
            $command = Get-Command Get-DOConfig -ErrorAction SilentlyContinue
            if ($command) { Get-DOConfig -ErrorAction Stop | Select-Object DownloadMode, DownloadModeProvider, DownBackLimitPct }
            else {
                $policy = Get-YtfRegistrySnapshot LocalMachine 'SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' (Get-YtfNativeView)
                if ($policy.Exists) { [pscustomobject]@{ DownloadMode = $policy.Value; DownloadModeProvider = 'registry-policy' } }
            }
        } $problems
        $defender = Get-YtfDiagnosticProbe 'defender-schedule' {
            Get-MpPreference -ErrorAction Stop | Select-Object ScanScheduleDay, ScanScheduleTime,
                ScanScheduleQuickScanTime, ScanAvgCPULoadFactor, ScanOnlyIfIdleEnabled
        } $problems
        $devices = @(Get-YtfDiagnosticProbe 'driver-state' {
            Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0 AND ConfigManagerErrorCode <> 22' -OperationTimeoutSec 8 -ErrorAction Stop |
                Select-Object -First 30 Name, PNPClass, ConfigManagerErrorCode
        } $problems)
        $events = @(Get-YtfDiagnosticProbe 'storage-events' { Get-YtfStorageEvents } $problems)
        $component = if ($ComponentHealth) { Get-YtfDiagnosticProbe 'component-health' { Get-YtfComponentHealth } $problems }
        $update = if ($UpdateHealth) { Get-YtfDiagnosticProbe 'update-health' { Get-YtfUpdateHealth } $problems }
        $findings = @(Get-YtfExtendedHealthFindings $devices $events $component $update)
        if (@($storage | Where-Object { $_.ReadErrorsUncorrected -gt 0 -or $_.WriteErrorsUncorrected -gt 0 }).Count) {
            $findings += New-YtfFinding 'disk-error-counter' 'Диск сообщил о неисправленных ошибках. Сохраните данные до нагрузки на накопитель.'
        }
        if ($preview -and $preview.Bytes -ge 256MB) {
            $findings += New-YtfFinding 'temporary-files' 'Есть старые файлы в пользовательской Temp. Просмотрите штатную очистку вручную.'
        }
        if ($delivery.DownloadMode -in @('Lan','Group','Internet',1,2,3)) {
            $findings += New-YtfFinding 'delivery-peering' 'Включён обмен обновлениями с другими ПК. Можно рассмотреть режим загрузки без раздачи.'
        }
        if (@($scheduled | Where-Object { $_.ThirdPartyCandidate -and $_.State -eq 'Running' }).Count) {
            $findings += New-YtfFinding 'scheduled-background' 'Есть работающие задания вне раздела Microsoft Windows. Проверьте назначение, автора и историю.'
        }
        if (@($io.Services | Where-Object { -not $_.SharedProcess -and $_.IoBytesPerSecond -ge 1MB }).Count) {
            $findings += New-YtfFinding 'service-io' 'Служебный процесс показал заметный ввод-вывод. На HDD проверьте активность в Мониторе ресурсов.'
        }
        [pscustomobject]@{
            CapturedUtc = [DateTime]::UtcNow.ToString('o')
            Platform = $Platform
            DeviceProblems = $devices
            RecentStorageEvents = $events
            ComponentHealth = $component
            UpdateHealth = $update
            StartupSources = $startup
            ProcessIo = $io
            Storage = $storage
            TemporaryFilesPreview = $preview
            DeliveryOptimization = $delivery
            DefenderSchedule = $defender
            Findings = $findings
            ScheduledTasks = $scheduled
            Features = $features
            ProbeErrors = $problems.ToArray()
        }
    } finally { Write-Progress -Activity 'Расширенная диагностика' -Completed }
}

function New-YtfFinding([string]$Id, [string]$Message, [string]$Evidence = 'observed') {
    if ($Id -in @('disk-unknown','paging-with-disk','browser-background','service-io','scheduled-background')) { $Evidence = 'review' }
    [pscustomobject]@{ Id = $Id; Message = $Message; Evidence = $Evidence }
}

function Get-YtfPressureFindings($Metrics) {
    if ($Metrics.CommitLimitMiB -gt 0 -and $null -ne $Metrics.CommittedMiB -and
        $Metrics.CommittedMiB / $Metrics.CommitLimitMiB -ge 0.8) {
        New-YtfFinding 'commit-pressure' 'Высокая доля выделенной памяти. Проверьте крупные процессы и оставьте файл подкачки управляемым Windows.'
        if ($Metrics.PageInputPerSecond -ge 10 -and $Metrics.DiskBytesPerSecond -ge 1MB) {
            New-YtfFinding 'paging-with-disk' 'Чтение страниц памяти совпало с активностью диска. Для подтверждения причины нужен длительный повторный замер.'
        }
    }
}

function Get-YtfBackgroundApps([object[]]$Snapshot) {
    $overlays = @('GameBar','GameBarFTServer','NVIDIA Share','NVIDIA Overlay','RTSS')
    foreach ($name in @('msedge','chrome','steam','Spotify','Discord','Teams','ms-teams','OneDrive','EpicGamesLauncher','GalaxyClient') + $overlays) {
        $processes = @($Snapshot | Where-Object ProcessName -eq $name)
        if (-not $processes.Count) { continue }
        $withWindow = @($processes | Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero }).Count
        [pscustomobject]@{
            Name = $name; Processes = $processes.Count; Overlay = ($name -in $overlays)
            BackgroundOnly = ($withWindow -eq 0 -and $name -in @('msedge', 'chrome'))
            WorkingSetMiB = [Math]::Round(($processes | Measure-Object WorkingSet64 -Sum).Sum / 1MB)
        }
    }
}

function Get-YtfStartupSources {
    $views = if ([Environment]::Is64BitOperatingSystem) { @('Registry64', 'Registry32') } else { @('Registry32') }
    foreach ($hive in @('CurrentUser','LocalMachine')) {
        $hiveViews = if ($hive -eq 'CurrentUser') { @((Get-YtfNativeView)) } else { $views }
        foreach ($view in $hiveViews) {
            foreach ($keyName in @('Run','RunOnce')) {
                $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, $view)
                try {
                    $key = $base.OpenSubKey("Software\Microsoft\Windows\CurrentVersion\$keyName")
                    if (-not $key) { continue }
                    try {
                        foreach ($name in $key.GetValueNames()) {
                            [pscustomobject]@{ Name = $name; Source = "$hive $keyName"; View = $view }
                        }
                    } finally { $key.Dispose() }
                } finally { $base.Dispose() }
            }
        }
    }
    foreach ($kind in @('Startup','CommonStartup')) {
        $directory = [Environment]::GetFolderPath($kind)
        if ($directory -and (Test-Path -LiteralPath $directory -PathType Container)) {
            Get-ChildItem -LiteralPath $directory -File -ErrorAction Stop | Select-Object -First 200 | ForEach-Object {
                [pscustomobject]@{ Name = $_.Name; Source = $kind; View = $null }
            }
        }
    }
}

function Get-YtfIoSnapshot {
    $processes = @(Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -OperationTimeoutSec 7 -ErrorAction Stop |
        Where-Object { $_.IDProcess -gt 0 })
    $allServices = @(Get-CimInstance Win32_Service -Filter "State='Running'" -OperationTimeoutSec 7 -ErrorAction Stop)
    $selected = @(
        foreach ($name in @('WSearch','SysMain')) {
            $service = Get-Service -Name $name -ErrorAction SilentlyContinue
            if (-not $service) { continue }
            $matching = @($allServices | Where-Object Name -eq $name)
            $pidValue = if ($matching.Count -eq 1) { $matching[0].ProcessId }
            $sample = $processes | Where-Object IDProcess -eq $pidValue | Select-Object -First 1
            [pscustomobject]@{
                Name = $name; Status = [string]$service.Status; Startup = [string]$service.StartType
                Requires = @($service.ServicesDependedOn | ForEach-Object Name)
                Dependents = @($service.DependentServices | ForEach-Object Name)
                SharedProcess = ($pidValue -gt 0 -and @($allServices | Where-Object ProcessId -eq $pidValue).Count -gt 1)
                IoBytesPerSecond = $sample.IODataBytesPersec
            }
        }
    )
    [pscustomobject]@{
        Scope = 'io-includes-file-network-and-device'
        TopProcesses = @($processes | Sort-Object IODataBytesPersec -Descending | Select-Object -First 12 Name, IDProcess, IOReadBytesPersec, IOWriteBytesPersec, IODataBytesPersec)
        Services = $selected
        SearchProcesses = @($processes | Where-Object Name -match '^Search(Indexer|ProtocolHost|FilterHost)(#\d+)?$' |
            Select-Object Name, IDProcess, IODataBytesPersec)
    }
}

function Get-YtfTempPreview([string]$Path, [int]$Limit = 2000) {
    $folder = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (-not $folder.PSIsContainer) { throw 'temp-path-not-directory' }
    for ($ancestor = $folder; $ancestor; $ancestor = $ancestor.Parent) {
        if ($ancestor.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'temp-path-reparse-point' }
    }
    $pending = New-Object 'System.Collections.Generic.Stack[object]'
    $pending.Push([pscustomobject]@{ Folder = $folder; Depth = 0 })
    $visited = 0
    $size = [long]0
    $count = 0
    $limited = $false
    $cutoff = [DateTime]::UtcNow.AddDays(-7)
    while ($pending.Count -and -not $limited) {
        $next = $pending.Pop()
        foreach ($entry in $next.Folder.EnumerateFileSystemInfos()) {
            if ($visited -ge $Limit) { $limited = $true; break }
            $visited++
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($entry -is [IO.DirectoryInfo]) {
                if ($next.Depth -lt 2) { $pending.Push([pscustomobject]@{ Folder = $entry; Depth = $next.Depth + 1 }) }
            } elseif ($entry.LastWriteTimeUtc -lt $cutoff) { $count++; $size += $entry.Length }
        }
    }
    [pscustomobject]@{ AgeDays = 7; Count = $count; Bytes = $size; Inspected = $visited; LimitReached = $limited; MaxDepth = 2 }
}

function Get-YtfPurposeHint([string[]]$ProcessNames) {
    $signals = [ordered]@{
        Gaming = @($ProcessNames | Where-Object { $_ -match '^(steam|EpicGamesLauncher|GalaxyClient|GameBar|Battle\.net)$' })
        Office = @($ProcessNames | Where-Object { $_ -match '^(WINWORD|EXCEL|POWERPNT|OUTLOOK|soffice(\.bin)?|DesktopEditors|ms-teams)$' })
        Media = @($ProcessNames | Where-Object { $_ -match '^(vlc|mpv|mpc-hc(64)?|MediaPlayer|foobar2000)$' })
    }
    $likely = @($signals.Keys | Where-Object { $signals[$_].Count -gt 0 })
    if ($likely.Count -eq 1) {
        return [pscustomobject]@{ Purpose = $likely[0]; Evidence = $signals[$likely[0]]; Confidence = 'process-snapshot' }
    }
    [pscustomobject]@{ Purpose = 'General'; Evidence = @(); Confidence = $(if ($likely.Count) { 'mixed' } else { 'unknown' }) }
}

function Get-YtfRestartEvidence {
    $update = $null
    try {
        $wua = New-Object -ComObject Microsoft.Update.SystemInfo -ErrorAction Stop
        try { $update = [bool]$wua.RebootRequired } finally { $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($wua) }
    } catch { Write-Verbose 'Windows Update Agent is unavailable.' }
    $native = Get-YtfNativeView
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $native)
    try {
        $cbs = $base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
        $servicing = $null -ne $cbs
        if ($cbs) { $cbs.Dispose() }
    } finally { $base.Dispose() }
    $renames = Get-YtfRegistrySnapshot LocalMachine 'SYSTEM\CurrentControlSet\Control\Session Manager' 'PendingFileRenameOperations' $native
    [pscustomobject]@{
        WindowsUpdate = $update
        ComponentServicing = $servicing
        PendingFileOperations = ($renames.Exists -and @($renames.Value | Where-Object { $_ }).Count -gt 0)
    }
}

function Get-YtfGraphicsEvidence([object[]]$Devices) {
    if (@($Devices | Where-Object { $_.PNPDeviceID -like 'ROOT\BASICDISPLAY\*' -or $_.Name -eq 'Microsoft Basic Display Adapter' }).Count) {
        return 'basic-display-driver-detected'
    }
    return 'application-acceleration-unknown'
}

function Get-YtfHealthFindings($Restart, [object[]]$Gpu, [string]$Power, [string]$Purpose, $Metrics) {
    if ($Restart.WindowsUpdate -or $Restart.ComponentServicing) {
        New-YtfFinding 'servicing-restart' 'Windows сообщает, что для обновления или обслуживания нужна перезагрузка.' 'confirmed'
    } elseif ($Restart.PendingFileOperations) {
        New-YtfFinding 'pending-file-operations' 'Есть отложенные операции с файлами. Проверьте необходимость перезагрузки после установки.' 'review'
    }
    if ((Get-YtfGraphicsEvidence $Gpu) -eq 'basic-display-driver-detected') {
        New-YtfFinding 'basic-display-driver' 'Обнаружен базовый драйвер отображения. Проверьте драйвер GPU и фактическое ускорение в вашем приложении.' 'confirmed'
    }
    if ($Metrics.CpuPercent -ge 70 -or $Metrics.DiskBytesPerSecond -ge 10MB) {
        New-YtfFinding 'busy-snapshot' 'Во время этого замера CPU или диск были заняты. Повторите замер в покое для поиска фоновой нагрузки.' 'observed'
    }
    if (($Power -eq 'a1841308-3541-4fab-bc81-f71556f20b4a' -and $Purpose -eq 'Gaming') -or
        ($Power -eq '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' -and $Purpose -in @('Office','Media'))) {
        New-YtfFinding 'power-purpose-mismatch' 'Активная схема питания может не подходить назначению ПК. Сравните со сбалансированной схемой.' 'review'
    }
}

function Get-YtfStorageEvents {
    $ids = @(7,51,55,129,153,157)
    $providers = @('disk','Ntfs','Microsoft-Windows-Ntfs','storahci','stornvme','storport','Microsoft-Windows-StorPort','iaStorA','iaStorAC','iaStorVD')
    try {
        Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = $ids; StartTime = (Get-Date).AddDays(-7) } -MaxEvents 60 -ErrorAction Stop |
            Where-Object { $_.ProviderName -in $providers } | Select-Object -First 20 Id, ProviderName, TimeCreated
    } catch {
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw }
    }
}

function ConvertFrom-YtfDismHealth([string]$Text, [int]$ExitCode) {
    if ($ExitCode -ne 0) { return 'unknown' }
    if ($Text -match 'No component store corruption detected') { return 'no-corruption-flag' }
    if ($Text -match 'component store is repairable') { return 'repairable' }
    if ($Text -match 'component store cannot be repaired|component store corruption cannot be repaired') { return 'not-repairable' }
    return 'unknown'
}

function Get-YtfComponentHealth {
    if (-not (Test-YtfAdmin)) { return [pscustomobject]@{ State = 'requires-admin'; ExitCode = $null } }
    $system = if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        Join-Path $env:windir 'Sysnative'
    } else { [Environment]::SystemDirectory }
    $result = & (Join-Path $system 'dism.exe') /English /Online /Cleanup-Image /CheckHealth
    $code = $LASTEXITCODE
    [pscustomobject]@{ State = ConvertFrom-YtfDismHealth ($result -join ' ') $code; ExitCode = $code }
}

function Get-YtfUpdateHealth {
    if (-not (Test-YtfAdmin)) { return [pscustomobject]@{ State = 'requires-admin'; InstallerBusy = $null } }
    $session = New-Object -ComObject Microsoft.Update.Session -ErrorAction Stop
    try {
        $installer = $session.CreateUpdateInstaller()
        try { [pscustomobject]@{ State = 'observed'; InstallerBusy = [bool]$installer.IsBusy } }
        finally { $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($installer) }
    } finally { $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($session) }
}

function Get-YtfExtendedHealthFindings([object[]]$Devices, [object[]]$Events, $Component, $Update) {
    if ($Update.InstallerBusy) {
        New-YtfFinding 'update-installing' 'Windows Update сообщает, что установка или удаление обновления уже идёт.' 'confirmed'
    }
    if (@($Devices | Where-Object ConfigManagerErrorCode -in @(10,28,31,39,43)).Count) {
        New-YtfFinding 'device-driver-problem' 'Windows сообщает об ошибках устройств. Сверьте коды в диспетчере устройств перед подбором драйвера.' 'confirmed'
    }
    if ($Events.Count -gt 0) {
        New-YtfFinding 'storage-event-warning' 'В журнале есть события диска или контроллера. Сохраните важные данные и проверьте конкретный накопитель.' 'review'
    }
    if ($Component.State -in @('repairable','not-repairable')) {
        New-YtfFinding 'component-store-flag' 'DISM сообщил о проблеме хранилища компонентов. Проверьте обслуживание Windows на отдельном этапе.' 'confirmed'
    }
}
