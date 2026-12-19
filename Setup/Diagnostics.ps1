function Get-YtfDiagnosticProbe([string]$Name, [scriptblock]$Probe, $Problems) {
    try { & $Probe } catch {
        $Problems.Add([pscustomobject]@{ Module = $Name; Code = 'unavailable' })
    }
}

function Get-YtfMetrics($Problems, [int]$Samples = 3, $Inventory) {
    $cpu = New-Object 'System.Collections.Generic.List[double]'
    $disk = New-Object 'System.Collections.Generic.List[double]'
    $memory = New-Object 'System.Collections.Generic.List[object]'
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
        $data = Get-YtfDiagnosticProbe 'commit-load' {
            Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -OperationTimeoutSec 5 -ErrorAction Stop
        } $Problems
        if ($data -and $data.CommitLimit -gt 0) { $memory.Add($data) }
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
        AvailableRamMiB = if ($memory.Count -eq $Samples) { [Math]::Round(($memory | Measure-Object AvailableMBytes -Average).Average) }
        CommittedMiB = if ($memory.Count -eq $Samples) { [Math]::Round(($memory | Measure-Object CommittedBytes -Average).Average / 1MB) }
        CommitLimitMiB = if ($memory.Count -eq $Samples) { [Math]::Round(($memory | Measure-Object CommitLimit -Minimum).Minimum / 1MB) }
        PageInputPerSecond = if ($memory.Count -eq $Samples) { [Math]::Round(($memory | Measure-Object PagesInputPersec -Average).Average, 1) }
        Processes = $processes
        RunningServices = $running
        StartupEntries = $startupEntries
        Samples = $Samples
        SampleIntervalMs = 1000
        ProbeDurationMs = $timer.ElapsedMilliseconds
    }
}

function Get-YtfRecommendation($Data, [string]$Purpose = 'General') {
    $reasons = @()
    $score = 0
    $disks = @($Data.PhysicalDisks | Where-Object { $_.IsSystemDisk })
    $hdd = $disks.Count -eq 1 -and $disks[0].Media -eq 'HDD' -and $disks[0].Bus -ne 'NVMe'
    if ($hdd) { $score++; $reasons += 'Системный накопитель — HDD.' }
    elseif ($disks.Count -eq 1 -and $disks[0].Bus -eq 'NVMe') { $reasons += 'Системный накопитель — NVMe.' }
    elseif ($disks.Count -eq 1 -and $disks[0].Media -eq 'SSD') { $reasons += 'Системный накопитель — SSD.' }
    $threads = ($Data.Cpu | Measure-Object NumberOfLogicalProcessors -Sum -ErrorAction SilentlyContinue).Sum
    if ($threads -gt 0 -and $threads -le 4) { $score++; $reasons += "До четырёх логических потоков CPU ($threads)." }
    $free = if ($null -ne $Data.Metrics.AvailableRamMiB) { $Data.Metrics.AvailableRamMiB }
        elseif ($null -ne $Data.Metrics.UsedRamMiB -and $Data.TotalRamMiB -gt 0) { $Data.TotalRamMiB - $Data.Metrics.UsedRamMiB }
    $memoryPressure = ($Data.TotalRamMiB -gt 0 -and $null -ne $free -and $free -lt 1024 -and $free / $Data.TotalRamMiB -lt 0.25) -or
        ($Data.Metrics.CommitLimitMiB -gt 0 -and $Data.Metrics.CommittedMiB / $Data.Metrics.CommitLimitMiB -ge 0.8)
    if ($memoryPressure) { $score += 2; $reasons += 'Замер показал дефицит доступной памяти или высокий commit.' }
    elseif ($Data.TotalRamMiB -gt 0 -and $Data.TotalRamMiB -le 4500) { $score++; $reasons += 'Доступно около 4 ГиБ ОЗУ или меньше.' }
    if ($null -ne $Data.Metrics.CpuPercent -and $Data.Metrics.CpuPercent -ge 55) {
        $score++; $reasons += 'Во время замера CPU был занят не менее чем на 55%.'
    }
    if ($Data.StartupAvailable -and $Data.Startup.Count -ge 10) { $score++; $reasons += 'Найдено не менее десяти записей автозагрузки.' }
    $storagePressure = $hdd -and $Data.Metrics.DiskBytesPerSecond -ge 3MB
    if ($storagePressure) { $score++; $reasons += 'При замере заметна активность диска.' }
    $diskWarning = @($disks | Where-Object Health -in @('Warning','Unhealthy')).Count -gt 0
    if ($diskWarning) { $reasons += 'Диск сообщает о проблеме. Интенсивное обслуживание исключается.' }
    if ($Data.ComputerType -eq 'Mobile') { $reasons += 'Обнаружен ноутбук. Рекомендации по питанию зависят от батареи.' }
    $preset = 'Standard'
    if ($score -ge 2) { $preset = 'Lightweight' }
    if ($score -ge 4 -and $hdd -and -not $diskWarning -and ($memoryPressure -or $storagePressure)) { $preset = 'Legacy' }
    $work = switch ($Purpose) {
        Office { 'Office сохраняет уведомления, синхронизацию и быстрый поиск.' }
        Media { 'Media сохраняет воспроизведение и нужные для него приложения.' }
        Gaming { 'Gaming сохраняет запуск игровых клиентов и отдельно рассматривает запись и оверлеи.' }
        default { 'General учитывает текущие задачи без предположений о назначении отдельных программ.' }
    }
    if ($score -eq 0) { $reasons += 'Замер не показал достаточных признаков повышенной нагрузки.' }
    [pscustomobject]@{ Preset = $preset; Reasons = $reasons + $work; Score = $score; Pressure = $memoryPressure; DiskWarning = $diskWarning }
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
                Select-Object Name, NumberOfCores, NumberOfLogicalProcessors
        } $problems)
        $computerType = Get-YtfDiagnosticProbe 'computer-type' {
            $computer = Get-CimInstance Win32_ComputerSystem -Property PCSystemType -OperationTimeoutSec 5 -ErrorAction Stop
            switch ($computer.PCSystemType) { 1 { 'Desktop' }; 2 { 'Mobile' }; 3 { 'Workstation' }; default { 'Unknown' } }
        } $problems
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
        $topProcesses = @(Get-YtfDiagnosticProbe 'top-processes' {
            Get-Process -ErrorAction Stop | Sort-Object WorkingSet64 -Descending | Select-Object -First 10 ProcessName,
                @{ Name = 'WorkingSetMiB'; Expression = { [Math]::Round($_.WorkingSet64 / 1MB) } }
        } $problems)
        $browserBackground = @(Get-YtfDiagnosticProbe 'known-background-apps' {
            Get-YtfBackgroundApps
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
        $findings = @()
        $systemVolume = @($volumes | Where-Object DeviceID -eq $os.SystemDrive)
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
        $data = [pscustomobject]@{
            CapturedUtc = [DateTime]::UtcNow.ToString('o')
            Platform = $Platform
            Cpu = $cpu
            ComputerType = $computerType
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
    foreach ($name in @('CpuPercent', 'DiskBytesPerSecond', 'UsedRamMiB', 'AvailableRamMiB', 'CommittedMiB', 'CommitLimitMiB', 'PageInputPerSecond', 'Processes', 'RunningServices', 'StartupEntries', 'ProbeDurationMs')) {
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
        $findings = @()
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

function New-YtfFinding([string]$Id, [string]$Message) {
    [pscustomobject]@{ Id = $Id; Message = $Message }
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

function Get-YtfBackgroundApps {
    $overlays = @('GameBar','GameBarFTServer','NVIDIA Share','NVIDIA Overlay','RTSS')
    foreach ($name in @('msedge','chrome','steam','Spotify','Discord','Teams','ms-teams','OneDrive','EpicGamesLauncher','GalaxyClient') + $overlays) {
        $processes = @(Get-Process -Name $name -ErrorAction SilentlyContinue)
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
