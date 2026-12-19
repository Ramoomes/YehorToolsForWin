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
    Write-Host "Рекомендованный пресет: $($Data.Recommendation.Preset)"
    foreach ($message in @($Data.Recommendation.Reasons) + @($Data.Advice)) { Write-Host "  $message" }
    if ($Data.ProbeErrors.Count) { Write-Host "Часть данных недоступна. Недоступных замеров: $($Data.ProbeErrors.Count)." }
}

function Show-YtfPlan($Plan) {
    foreach ($item in $Plan) {
        $before = if ($item.Current.Exists) { $item.Current.Value } else { 'нет значения' }
        $status = switch ($item.Status) {
            ready { "$before → $($item.Target.Value)" }
            'already-set' { 'уже настроено' }
            'missing-key' { 'раздел недоступен' }
            'managed' { 'управляется политикой Windows' }
            'read-failed' { 'чтение недоступно' }
            'unexpected-value' { 'неизвестный формат состояния' }
            'unknown-recording-state' { 'состояние записи неизвестно' }
            default { 'пропуск по совместимости' }
        }
        Write-Host "$($item.Rule.Name) [$status]"
        Write-Host "  $($item.Rule.Benefit). $($item.Rule.Caveat)"
    }
}

function Select-YtfPlan($Plan) {
    $rows = @($Plan | Where-Object { $_.Status -eq 'ready' -and $_.Relevant })
    if (-not $rows.Count) { Write-Host 'В этом профиле сейчас нет применимых настроек.'; return }
    $selected = @{}
    for ($i = 0; $i -lt $rows.Count; $i++) { $selected[$i] = [bool]$rows[$i].Suggested }
    $position = 0
    try {
        if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { throw 'no-console' }
        while ($true) {
            Clear-Host
            Write-Host 'YehorSetup — выберите настройки'
            Write-Host ''
            for ($i = 0; $i -lt $rows.Count; $i++) {
                $cursor = if ($position -eq $i) { '>' } else { ' ' }
                $check = if ($selected[$i]) { 'x' } else { ' ' }
                $risk = if ($rows[$i].Rule.Risk -eq 'conditional') { ' (по согласованию)' } else { '' }
                Write-Host "$cursor [$check] $($rows[$i].Rule.Name)$risk"
            }
            Write-Host ''
            Write-Host $rows[$position].Rule.Caveat
            Write-Host '↑/↓ — строка  Пробел — выбор  Enter — просмотр плана  Esc — отмена'
            switch ([Console]::ReadKey($true).Key) {
                UpArrow { $position = ($position + $rows.Count - 1) % $rows.Count }
                DownArrow { $position = ($position + 1) % $rows.Count }
                Spacebar { $selected[$position] = -not $selected[$position] }
                Enter {
                    for ($i = 0; $i -lt $rows.Count; $i++) { if ($selected[$i]) { $rows[$i] } }
                    return
                }
                Escape { return }
            }
        }
    } catch {
        for ($i = 0; $i -lt $rows.Count; $i++) { Write-Host "$($i + 1). $($rows[$i].Rule.Name)" }
        $numbers = (Read-Host 'Номера через запятую или Enter для отмены') -split '\s*,\s*'
        for ($i = 0; $i -lt $rows.Count; $i++) { if ([string]($i + 1) -in $numbers) { $rows[$i] } }
    }
}

function Show-YtfRun($Report) {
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
