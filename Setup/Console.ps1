function Show-YtfDiagnostics($Data) {
    Write-Host "Windows: $($Data.Platform.Name), $($Data.Platform.Architecture), сборка $($Data.Platform.Build)"
    Write-Host "CPU: $(($Data.Cpu.Name) -join ', ')"
    Write-Host "GPU: $(($Data.Gpu.Name) -join ', ')"
    Write-Host "Выявлено ОЗУ, МиБ: $($Data.TotalRamMiB)"
    foreach ($disk in $Data.PhysicalDisks) {
        Write-Host "Диск: $($disk.Name) | $($disk.Media) | $($disk.Bus) | $($disk.Health)"
    }
    foreach ($volume in $Data.Volumes) {
        if ($null -ne $volume.FreeSpace) {
            Write-Host "$($volume.DeviceID) свободно $([Math]::Round($volume.FreeSpace / 1GB, 1)) ГиБ"
        }
    }
    Write-Host "Нагрузка CPU (%): $($Data.Metrics.CpuPercent) | Процессы: $($Data.Metrics.Processes) | Автозагрузка: $($Data.Startup.Count)"
    if ($Data.Metrics.CommitLimitMiB -gt 0) {
        Write-Host "Выделенная память: $($Data.Metrics.CommittedMiB) / $($Data.Metrics.CommitLimitMiB) МиБ"
    }
    Write-Host "Рекомендованный пресет: $($Data.Recommendation.Preset)"
    foreach ($message in @($Data.Recommendation.Reasons) + @($Data.Advice)) { Write-Host "  $message" }
    if ($Data.ProbeErrors.Count) { Write-Host "Часть данных недоступна. Недоступных замеров: $($Data.ProbeErrors.Count)." }
}

function Get-YtfPlanStatus($Item) {
    switch ($Item.Status) {
        ready {
            if (-not $Item.Target.Exists) { 'готово к отключению' }
            else { 'готово к применению' }
        }
        'already-set' { 'уже настроено' }
        'not-present' { 'нет активной записи' }
        'missing-key' { 'раздел недоступен' }
        'managed' { 'действует существующая политика' }
        'managed-computer' { 'компьютер в управляемой среде' }
        'requires-admin' { 'нужны права администратора' }
        'read-failed' { 'чтение недоступно' }
        'unexpected-value' { 'неизвестный формат состояния' }
        'unrecognized-startup' { 'команда или подпись не распознана' }
        'application-unavailable' { 'приложение или требуемая версия не найдены' }
        'scheme-unavailable' { 'нет одной из штатных схем' }
        'different-scheme' { 'активна другая схема' }
        'experimental-profile' { 'доступно для ручного эксперимента в Legacy' }
        'service-unavailable' { 'служба не найдена' }
        'service-mode-unrecognized' { 'исходный тип службы не подходит для эксперимента' }
        'service-has-dependents' { 'есть зависимые службы' }
        'no-healthy-system-hdd' { 'исправный системный HDD не подтверждён' }
        'no-search-io-evidence' { 'заметный ввод-вывод индексатора не обнаружен' }
        'not-on-battery' { 'работа от аккумулятора не подтверждена' }
        default { 'пропуск по совместимости' }
    }
}

function Show-YtfPlan($Plan) {
    $ready = @($Plan | Where-Object Status -eq 'ready').Count
    Write-Host "Доступно: $ready из $(@($Plan).Count)"
    foreach ($group in $Plan | Group-Object { $_.Rule.Category }) {
        Write-Host ''
        Write-Host $group.Name
        foreach ($item in $group.Group) {
            $risk = if ($item.Rule.Risk -eq 'conditional') { 'по согласию' } else { 'низкий риск' }
            Write-Host "  $($item.Rule.Name) [$risk; $(Get-YtfPlanStatus $item)]"
            Write-Host "  $($item.Rule.Benefit). $($item.Rule.Caveat)"
            if ($item.Reason) { Write-Host "  $($item.Reason)" }
        }
    }
}

function Select-YtfPlan($Plan) {
    $rows = @($Plan | Where-Object { $_.Status -eq 'ready' -and $_.Relevant })
    if (-not $rows.Count) { Show-YtfPlan $Plan; return }
    $selected = @{}
    for ($i = 0; $i -lt $rows.Count; $i++) { $selected[$i] = [bool]$rows[$i].Suggested }
    $position = 0
    try {
        if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { throw 'no-console' }
        while ($true) {
            Clear-Host
            $pageSize = [Math]::Max(4, [Math]::Min(10, [Console]::WindowHeight - 11))
            $start = [int]([Math]::Floor($position / $pageSize) * $pageSize)
            $end = [Math]::Min($rows.Count, $start + $pageSize)
            $count = @($selected.Values | Where-Object { $_ }).Count
            Write-Host "YehorSetup | доступно $($rows.Count) | выбрано $count | строки $($start + 1)–$end"
            Write-Host ''
            for ($i = $start; $i -lt $end; $i++) {
                $cursor = if ($position -eq $i) { '>' } else { ' ' }
                $check = if ($selected[$i]) { 'x' } else { ' ' }
                $risk = if ($rows[$i].Rule.Risk -eq 'conditional') { ' (согласие)' } else { '' }
                $recommendation = if ($rows[$i].Recommended) { ' [проверить]' } else { '' }
                Write-Host "$cursor [$check] $($rows[$i].Rule.Category) | $($rows[$i].Rule.Name)$risk$recommendation"
            }
            Write-Host ''
            Write-Host $rows[$position].Rule.Caveat
            if ($rows[$position].Reason) { Write-Host $rows[$position].Reason }
            Write-Host '↑/↓ — строка   PgUp/PgDn — страница   Пробел — выбор   Enter — план   Esc — отмена'
            switch ([Console]::ReadKey($true).Key) {
                UpArrow { $position = ($position + $rows.Count - 1) % $rows.Count }
                DownArrow { $position = ($position + 1) % $rows.Count }
                PageUp { $position = [Math]::Max(0, $position - $pageSize) }
                PageDown { $position = [Math]::Min($rows.Count - 1, $position + $pageSize) }
                Spacebar { $selected[$position] = -not $selected[$position] }
                Enter {
                    for ($i = 0; $i -lt $rows.Count; $i++) { if ($selected[$i]) { $rows[$i] } }
                    return
                }
                Escape { return }
            }
        }
    } catch {
        for ($i = 0; $i -lt $rows.Count; $i++) { Write-Host "$($i + 1). $($rows[$i].Rule.Category) | $($rows[$i].Rule.Name)" }
        $numbers = (Read-Host 'Номера через запятую или Enter для отмены') -split '\s*,\s*'
        for ($i = 0; $i -lt $rows.Count; $i++) { if ([string]($i + 1) -in $numbers) { $rows[$i] } }
    }
}

function Show-YtfRun($Report) {
    Write-Host "Применено: $(@($Report.Operations | Where-Object Status -eq 'applied').Count) из $(@($Report.Operations).Count)"
    foreach ($operation in $Report.Operations) {
        $status = switch ($operation.Status) {
            applied { 'применено и проверено' }
            skipped { 'пропущено' }
            interrupted { 'операция прервана, требуется восстановление' }
            default { $operation.Status }
        }
        Write-Host "$($operation.Id): $status [$($operation.Code)]"
    }
    if ($Report.Metrics) {
        Write-Host 'Изменения показателей за время сеанса зависят от текущей нагрузки.'
        foreach ($entry in $Report.Metrics.PSObject.Properties) {
            $value = $entry.Value
            if ($null -ne $value.Delta) { Write-Host "  $($entry.Name): $($value.Before) → $($value.After) (Δ $($value.Delta))" }
        }
    }
    Write-Host 'Для проверки визуальных изменений выйдите из учётной записи и войдите снова.'
}
