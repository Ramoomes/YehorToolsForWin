#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Interactive', 'Diagnose', 'DeepDiagnose', 'Plan', 'Apply', 'Restore', 'Export', 'Send', 'CheckUpdate', 'Baseline', 'Compare', 'History', 'Reports', 'Maintenance', 'SelfTest')]
    [string]$Mode = 'Interactive',
    [ValidateSet('Auto', 'Standard', 'Lightweight', 'Legacy', 'Custom')]
    [string]$Preset = 'Auto',
    [ValidateSet('General', 'Media', 'Office', 'Gaming')]
    [string]$Purpose = 'General',
    [string[]]$Include,
    [string[]]$Exclude,
    [switch]$Approve,
    [switch]$RestoreAll,
    [ValidateSet('Preview','Analyze','Optimize','TempList','RecycleTemp','GamingSettings')][string]$MaintenanceAction = 'Preview',
    [ValidatePattern('^[A-Za-z]$')][string]$DriveLetter,
    [string]$TempName,
    [switch]$ApproveMaintenance,
    [switch]$ComponentHealth,
    [switch]$UpdateHealth,
    [switch]$ShowSummary,
    [ValidateSet('Home','Recovery','Preferences')][string]$StartPage = 'Home',
    [switch]$AllowConditional,
    [switch]$Consent,
    [string]$StateRoot,
    [string]$ReportPath,
    [ValidatePattern('^[a-f0-9]{32}$')][string]$TransactionId,
    [ValidatePattern('^[a-z0-9-]+$')][string]$RuleId,
    [ValidateRange(3,15)][int]$Samples = 3,
    [ValidatePattern('^[a-f0-9]{40}$')]
    [string]$Revision = ('0' * 40),
    [uri]$GatewayUri = 'https://yehortools-gateway.ordo-bot.workers.dev'
)

$ErrorActionPreference = 'Stop'
foreach ($module in @('Platform', 'Adapters', 'Startup', 'Engine', 'Catalog', 'Diagnostics', 'Console', 'Reports', 'Maintenance')) {
    . (Join-Path $PSScriptRoot "Setup/$module.ps1")
}
if (-not $GatewayUri.IsAbsoluteUri -or $GatewayUri.Scheme -ne 'https' -or -not $GatewayUri.Host -or
    $GatewayUri.AbsolutePath -ne '/' -or $GatewayUri.UserInfo -or $GatewayUri.Query -or $GatewayUri.Fragment) {
    throw 'Адрес шлюза должен быть HTTPS-адресом без пути, параметров и учётных данных.'
}
$gateway = $GatewayUri.GetLeftPart([UriPartial]::Authority)
if ($Mode -eq 'SelfTest') {
    $rules = @(Get-YtfRules)
    if ($rules.Count -eq 0 -or @($rules.Id | Select-Object -Unique).Count -ne $rules.Count) { throw 'invalid-catalog' }
    Write-Output "YehorSetup: $($rules.Count) rules"
    return
}
if ($Mode -in @('Export', 'Send')) {
    if (-not $ReportPath) { throw 'Укажите -ReportPath.' }
    if ($Mode -eq 'Send' -and -not $Consent) { throw 'Для отправки требуется явное согласие: -Consent.' }
    $file = Get-Item -LiteralPath $ReportPath
    if ($file.PSIsContainer -or $file.Length -gt 65536) { throw 'Файл отчёта больше 64 КиБ или недоступен.' }
    $report = Get-Content -LiteralPath $ReportPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $payload = ConvertTo-YtfReportEnvelope $report | ConvertTo-Json -Depth 6
    if ($Mode -eq 'Export') { $payload; return }
    $previousTls = [Net.ServicePointManager]::SecurityProtocol
    try {
        [Net.ServicePointManager]::SecurityProtocol = $previousTls -bor [Net.SecurityProtocolType]::Tls12
        $request = @{
            Uri = "$gateway/setup-report"; Method = 'Post'; ContentType = 'application/json; charset=utf-8'
            Body = [Text.Encoding]::UTF8.GetBytes($payload); TimeoutSec = 15; MaximumRedirection = 0
        }
        $reply = Invoke-RestMethod @request
        if ($reply.accepted -ne $true -or $reply.id -ne $report.Id) { throw 'Шлюз не подтвердил приём отчёта.' }
        $reply
    } finally { [Net.ServicePointManager]::SecurityProtocol = $previousTls }
    return
}
if ($Mode -eq 'CheckUpdate') {
    $previousTls = [Net.ServicePointManager]::SecurityProtocol
    try {
        [Net.ServicePointManager]::SecurityProtocol = $previousTls -bor [Net.SecurityProtocolType]::Tls12
        $info = Invoke-RestMethod -Uri "$gateway/version.json" -TimeoutSec 15 -MaximumRedirection 0
        if ($info.revision -notmatch '^[a-f0-9]{40}$' -or $info.version -notmatch '^\d+\.\d+\.\d+-(alpha|rc)\.\d+$') {
            throw 'Шлюз не предоставил информацию о версии в ожидаемом формате.'
        }
        [pscustomobject]@{
            LocalRevision = $Revision; PublishedRevision = $info.revision; PublishedVersion = $info.version
            SameRevision = ($Revision -eq $info.revision)
        }
    } finally { [Net.ServicePointManager]::SecurityProtocol = $previousTls }
    return
}
if ($Mode -in @('Apply', 'Restore') -and -not $Approve) { throw 'Для изменения системы требуется -Approve.' }

if ($Mode -eq 'Interactive') { Write-Host 'YehorSetup | определяем систему...' }
$platform = Get-YtfPlatform
if (-not $platform.Supported) { throw "Целевая система Windows 10 x86/x64. Обнаружено: $($platform.Family) $($platform.Architecture)." }
if (-not $StateRoot) { $StateRoot = Join-Path $env:LOCALAPPDATA 'YehorToolsForWin/Setup' }
$state = [IO.Path]::GetFullPath($StateRoot)
if ($Mode -eq 'Reports') { Show-YtfLocalReports $state $ReportPath; return }
if ($Mode -eq 'History') { Get-YtfHistory $state (Get-YtfOwner); return }
if ($Mode -eq 'Restore') {
    $owner = Get-YtfOwner
    $adapter = New-YtfAdapter
    if ($RestoreAll) {
        if ($TransactionId -or $RuleId) { throw 'Комплексный откат запускается без выбора отдельной настройки.' }
        Invoke-YtfRestoreAll $platform $state $owner $adapter
    } else { Invoke-YtfRestore $platform $state $owner $adapter $TransactionId $RuleId }
    return
}
if ($Mode -eq 'Maintenance') {
    $temp = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp'
    switch ($MaintenanceAction) {
        GamingSettings { Start-Process 'ms-settings:gaming-gamemode'; return }
        TempList { Get-YtfTempCandidates $temp; return }
        RecycleTemp {
            if (-not $ApproveMaintenance -or -not $TempName) { throw 'Укажите ровно один файл из TempList и -ApproveMaintenance.' }
            Move-YtfTempToRecycleBin $temp $TempName
            return
        }
    }
    if (-not $DriveLetter) { throw 'Укажите букву диска без двоеточия.' }
    if ($MaintenanceAction -eq 'Preview') { Get-YtfVolumePlan $DriveLetter[0]; return }
    if ($MaintenanceAction -eq 'Optimize' -and -not $ApproveMaintenance) { throw 'Для обслуживания нужен -ApproveMaintenance. Откат недоступен.' }
    Invoke-YtfVolumeMaintenance $DriveLetter[0] -Analyze:($MaintenanceAction -eq 'Analyze')
    return
}
if ($Mode -eq 'Diagnose') {
    $quick = Get-YtfDiagnostics $platform $Purpose
    if ($ShowSummary) { Show-YtfDiagnostics $quick }
    else { $quick }
    return
}
if ($Mode -eq 'DeepDiagnose') { Get-YtfExtendedDiagnostics $platform -ComponentHealth:$ComponentHealth -UpdateHealth:$UpdateHealth; return }
if ($Mode -in @('Baseline', 'Compare')) {
    $problems = New-Object 'System.Collections.Generic.List[object]'
    $metrics = Get-YtfMetrics $problems -Samples $Samples
    $owner = Get-YtfOwner
    if ($Mode -eq 'Baseline') { Save-YtfBaseline $state $platform $owner $metrics }
    else { Compare-YtfBaseline $state $platform $owner $metrics }
    return
}
$adapter = New-YtfAdapter
$preference = Get-YtfPreferences $state
if (-not $PSBoundParameters.ContainsKey('Preset')) { $Preset = $preference.Preset }
if (-not $PSBoundParameters.ContainsKey('Purpose')) { $Purpose = $preference.Purpose }
$configuredPreset = $Preset

$diagnostics = $null
$diagnostics = Get-YtfDiagnostics $platform $Purpose
if ($Preset -eq 'Auto') { $Preset = $diagnostics.Recommendation.Preset }
$known = @((Get-YtfRules).Id)
foreach ($id in @($Include) + @($Exclude)) { if ($id -and $id -notin $known) { throw "Неизвестная настройка: $id" } }
if ($Mode -in @('Plan', 'Apply')) {
    $plan = @(New-YtfPlan $platform $Preset $Purpose $adapter $diagnostics)
    if ($Mode -eq 'Plan') { $plan; return }
    $selection = @($plan | Where-Object {
        if ($_.Status -ne 'ready') { return $false }
        if ($_.Rule.Id -in $Exclude) { return $false }
        if ($_.Rule.Risk -eq 'conditional') { return ($AllowConditional -and $_.Rule.Id -in $Include -and $_.Relevant) }
        if ($Include) { return ($_.Rule.Id -in $Include) }
        return $_.Suggested
    })
    $selectedIds = @($selection | ForEach-Object { $_.Rule.Id })
    $denied = @($plan | Where-Object { $_.Rule.Id -in $Include -and $_.Rule.Id -notin $Exclude -and $_.Status -eq 'ready' -and $_.Rule.Id -notin $selectedIds })
    if ($denied.Count) { throw 'Условной настройке требуется подходящий профиль и -AllowConditional.' }
    if (-not $selection.Count) { $plan; return }
    $problems = New-Object 'System.Collections.Generic.List[object]'
    $before = if ($diagnostics) { $diagnostics.Metrics } else { Get-YtfMetrics $problems }
    $operations = @(Invoke-YtfApply $platform $state (Get-YtfOwner) $selection $adapter)
    $after = Get-YtfMetrics $problems
    Save-YtfRun $state $platform $before $after $operations $Revision
    return
}

Show-YtfDiagnostics $diagnostics
while ($true) {
    Write-Host ''
    Write-Host "Пресет $Preset | назначение $Purpose"
    Write-Host '[1] Настройки  [2] Пресет и назначение  [3] Диагностика'
    Write-Host '[4] Восстановление  [5] Последний отчёт  [6] Проверить версию'
    Write-Host '[7] Сохранить базовый замер  [8] Сравнить с базовым замером'
    Write-Host '[9] Расширенная диагностика  [К] Каталог  [И] История'
    Write-Host '[М] Обслуживание  [0] Назад'
    try {
        $menuChoice = switch ($StartPage) {
            Recovery { '4' }
            Preferences { '2' }
            default { Read-Host 'Выбор' }
        }
        $StartPage = 'Home'
        switch ($menuChoice) {
            '1' {
                $plan = @(New-YtfPlan $platform $Preset $Purpose $adapter $diagnostics)
                $selection = @(Select-YtfPlan $plan)
                if (-not $selection.Count) { break }
                Show-YtfPlan $selection
                if ((Read-Host 'Введите 1 для применения') -ne '1') { break }
                if (@($selection | Where-Object { $_.Rule.Risk -eq 'conditional' }).Count -and
                    (Read-Host 'Подтвердите условные изменения словом ПРИМЕНИТЬ') -cne 'ПРИМЕНИТЬ') { break }
                $problems = New-Object 'System.Collections.Generic.List[object]'
                $before = Get-YtfMetrics $problems
                $operations = @(Invoke-YtfApply $platform $state (Get-YtfOwner) $selection $adapter)
                $after = Get-YtfMetrics $problems
                $report = Save-YtfRun $state $platform $before $after $operations $Revision
                Show-YtfRun $report
            }
            '2' {
                Write-Host 'Standard — минимум изменений. Lightweight — легче оболочка.'
                Write-Host 'Legacy — меньше визуальных переходов. Custom — ручной выбор.'
                $choice = Read-Host 'Auto / Standard / Lightweight / Legacy / Custom'
                if ($choice -in @('Auto','Standard','Lightweight','Legacy','Custom')) {
                    $configuredPreset = $choice
                    $Preset = if ($choice -eq 'Auto') { $diagnostics.Recommendation.Preset } else { $choice }
                }
                $target = Read-Host 'General — обычное / Media — интернет и видео / Office — офис / Gaming — игры'
                if ($target -in @('General','Media','Office','Gaming')) { $Purpose = $target }
                $diagnostics.Recommendation = Get-YtfRecommendation $diagnostics $Purpose
                if ($configuredPreset -eq 'Auto') { $Preset = $diagnostics.Recommendation.Preset }
                Save-YtfPreferences $state $configuredPreset $Purpose
                switch ($Purpose) {
                    Media { Write-Host 'Аппаратное декодирование видео и звук сохраняются. Проверьте одинаковое видео до и после.' }
                    Office { Write-Host 'Поиск, печать и синхронизация документов сохраняются.' }
                    Gaming { Write-Host 'Если включена фоновая запись, её можно отключить отдельным пунктом.' }
                }
            }
            '3' {
                $diagnostics = Get-YtfDiagnostics $platform $Purpose
                if ($configuredPreset -eq 'Auto') { $Preset = $diagnostics.Recommendation.Preset }
                Show-YtfDiagnostics $diagnostics
                if ((Read-Host 'Введите 1, чтобы сохранить подробную диагностику локально') -eq '1') {
                    $null = [IO.Directory]::CreateDirectory($state)
                    $path = Join-Path $state ('diagnostics-' + [guid]::NewGuid().ToString('N') + '.json')
                    Save-YtfJson $path $diagnostics
                    Write-Host "Диагностика: $path"
                }
            }
            '4' {
                $owner = Get-YtfOwner
                $history = @(Get-YtfHistory $state $owner | Where-Object Status -ne 'restored')
                if (-not $history.Count) { Write-Host 'Активных операций в журнале нет.'; break }
                $history | Select-Object -Last 12 | Format-Table -AutoSize | Out-Host
                $transaction = Read-Host 'ID операции, * для всех или Enter для последней'
                if ($transaction -eq '*') {
                    if ((Read-Host 'Введите 1 для отката всех активных операций') -eq '1') {
                        Invoke-YtfRestoreAll $platform $state $owner $adapter | Format-Table -AutoSize | Out-Host
                    }
                    break
                }
                if ($transaction -and $transaction -notmatch '^[a-f0-9]{32}$') { Write-Host 'Неверный ID.'; break }
                $rule = Read-Host 'ID настройки или Enter для всей операции'
                if ($rule -and $rule -notin $known) { Write-Host 'Неизвестная настройка.'; break }
                if ((Read-Host 'Введите 1 для восстановления') -eq '1') {
                    $restored = @(Invoke-YtfRestore $platform $state $owner $adapter $transaction $rule)
                    if ($restored.Count) { $restored | Format-Table -AutoSize | Out-Host }
                    else { Write-Host 'Активных операций в журнале нет.' }
                }
            }
            '5' {
                $last = Get-ChildItem -LiteralPath $state -Filter 'result-*.json' -File -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
                if ($last) {
                    Show-YtfRun (Get-Content -LiteralPath $last.FullName -Raw -Encoding UTF8 | ConvertFrom-Json)
                    Write-Host $last.FullName
                } else { Write-Host 'Отчётов пока нет.' }
            }
            '6' { & $PSCommandPath -Mode CheckUpdate -Revision $Revision -GatewayUri $GatewayUri | Format-List | Out-Host }
            '7' {
                if ((Read-Host 'Введите 1, чтобы записать или заменить базовый замер') -eq '1') {
                    & $PSCommandPath -Mode Baseline -StateRoot $state -Revision $Revision
                }
            }
            '8' {
                $comparison = & $PSCommandPath -Mode Compare -StateRoot $state -Revision $Revision
                Write-Host $comparison.Method
                $comparison.Metrics.PSObject.Properties | ForEach-Object {
                    $result = $_.Value
                    if ($null -ne $result.Delta) { Write-Host "$($_.Name): $($result.Before) → $($result.After) (Δ $($result.Delta))" }
                }
            }
            '9' {
                $data = Get-YtfExtendedDiagnostics $platform
                foreach ($finding in $data.Findings) { Write-Host $finding.Message }
                if ($data.TemporaryFilesPreview) {
                    Write-Host "Предпросмотр Temp: $($data.TemporaryFilesPreview.Count) файлов; проверено $($data.TemporaryFilesPreview.Inspected) записей."
                }
                Write-Host "Задач доступно: $($data.ScheduledTasks.Count). Компонентов доступно: $($data.Features.Count)."
                if ($data.ProbeErrors.Count) { Write-Host 'Для части компонентов чтение недоступно.' }
                if ((Read-Host 'Введите 1, чтобы сохранить результаты локально') -eq '1') {
                    $null = [IO.Directory]::CreateDirectory($state)
                    $path = Join-Path $state ('components-' + [guid]::NewGuid().ToString('N') + '.json')
                    Save-YtfJson $path $data
                    Write-Host "Отчёт: $path"
                }
            }
            'м' {
                Write-Host '[1] План обслуживания диска  [2] Анализ диска  [3] Список Temp  [4] Game Mode'
                $choice = Read-Host 'Выбор'
                if ($choice -eq '3') {
                    & $PSCommandPath -Mode Maintenance -MaintenanceAction TempList | Format-Table -AutoSize | Out-Host
                    break
                }
                if ($choice -eq '4') { & $PSCommandPath -Mode Maintenance -MaintenanceAction GamingSettings; break }
                if ($choice -in @('1','2')) {
                    $letter = Read-Host 'Буква тома'
                    if ($letter -match '^[A-Za-z]$') {
                        $operation = if ($choice -eq '2') { 'Analyze' } else { 'Preview' }
                        & $PSCommandPath -Mode Maintenance -MaintenanceAction $operation -DriveLetter $letter | Format-List | Out-Host
                    }
                }
            }
            'и' { Get-YtfHistory $state (Get-YtfOwner) | Select-Object -Last 24 | Format-Table -AutoSize | Out-Host }
            'к' { Show-YtfPlan @(New-YtfPlan $platform $Preset $Purpose $adapter $diagnostics) }
            '0' { return }
        }
    } catch { Write-Host "Операция остановлена. $($_.Exception.Message)" -ForegroundColor Yellow }
}
