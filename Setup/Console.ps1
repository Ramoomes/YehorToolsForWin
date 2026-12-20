function Get-YtfUiStatus([string]$Status) {
    switch -Exact ($Status) {
        ready { 'готово к установке' }
        installed { 'установлено' }
        'requires-admin' { 'необходимы права администратора' }
        'already-set' { 'уже настроено' }
        'already-present' { 'уже установлено' }
        'not-present' { 'не обнаружено' }
        unsupported { 'не поддерживается' }
        skipped { 'пропущено' }
        failed { 'ошибка' }
        error { 'ошибка' }
        pending { 'ожидает выполнения' }
        downloading { 'загрузка' }
        running { 'выполняется' }
        'waiting-reboot' { 'ожидает перезагрузки' }
        interrupted { 'прервано, требуется восстановление' }
        ok { 'выполнено' }
        applied { 'применено и проверено' }
        'shortcut-unavailable-or-conflict' { 'ярлык недоступен или обнаружен конфликт' }
        'changed-since-preview' { 'состояние изменилось после просмотра' }
        'recover-before-retry' { 'восстановите исходное состояние перед повтором' }
        'read-failed' { 'чтение недоступно' }
        ineligible { 'условия применения не выполнены' }
        selected { 'выбрано' }
        completed { 'завершено' }
        'restart-required' { 'нужна перезагрузка' }
        'verified-after-reboot' { 'проверено после перезагрузки' }
        'verify-failed-after-reboot' { 'установка после перезагрузки не подтверждена' }
        'verified-path' { 'программа обнаружена' }
        verified { 'результат проверен' }
        'package-changed' { 'пакет изменился с момента подтверждения' }
        'retry-declined' { 'повтор установки отменён' }
        'found-after-interruption' { 'программа обнаружена после прерывания' }
        'interrupted-result-unknown' { 'результат прерванной операции неизвестен' }
        'insufficient-space' { 'на диске библиотеки не хватает места' }
        'insufficient-system-space' { 'на системном диске не хватает места' }
        'signature-untrusted' { 'не удалось подтвердить подпись издателя' }
        'reboot-state-unavailable' { 'состояние перезагрузки недоступно' }
        'download-failed' { 'загрузка не удалась' }
        'hash-failed' { 'контрольная сумма не совпала' }
        'signature-failed' { 'проверка подписи не удалась' }
        'install-failed' { 'установка не удалась' }
        'prepare-failed' { 'невозможно подготовить установку' }
        'verify-failed' { 'результат не подтверждён' }
        'maintenance-failed' { 'обслуживание не удалось' }
        'folder-exists' { 'папка программы уже существует' }
        'executable-not-found' { 'исполняемый файл не обнаружен' }
        'Defrag' { 'дефрагментация HDD' }
        'ReTrim' { 'повторная отправка TRIM' }
        'Prepared' { 'план сохранён' }
        'Optimizing' { 'настройка Windows' }
        'Maintaining' { 'обслуживание диска' }
        'Installing' { 'установка программ' }
        'Measuring' { 'повторная диагностика' }
        default { if ($Status) { "см. код в отчёте ($Status)" } }
    }
}

function Write-YtfConsoleLine([string]$Text, [ConsoleColor]$Color = 'Cyan') {
    try {
        if ([Console]::IsOutputRedirected -or $Host.UI.RawUI.BackgroundColor -eq $Color) { Write-Host $Text; return }
    } catch { Write-Host $Text; return }
    Write-Host $Text -ForegroundColor $Color
}

function Write-YtfStatusLine([string]$Text, [string]$Status) {
    $color = switch ($Status) {
        { $_ -in 'installed','ok','applied','already-set' } { 'Green' }
        { $_ -in 'requires-admin','waiting-reboot','pending','interrupted' } { 'Yellow' }
        { $_ -in 'failed','error' } { 'Red' }
        { $_ -in 'skipped','unsupported','not-present' } { 'Gray' }
        default { 'Cyan' }
    }
    Write-YtfConsoleLine $Text $color
}

function Write-YtfWizardStage([int]$Step, [string]$Title) {
    Write-Host ''
    Write-YtfConsoleLine "Мастер настройки | $Step/10 | $Title"
}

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
    $cpuLoad = if ($null -eq $Data.Metrics.CpuPercent) { 'Недоступно' }
        else { "$($Data.Metrics.CpuPercent)% ($($Data.Metrics.CpuSampleCount)/$($Data.Metrics.Samples) замеров)" }
    Write-Host "Нагрузка CPU: $cpuLoad | Процессы: $($Data.Metrics.Processes) | Автозагрузка: $($Data.Startup.Count)"
    if ($Data.Metrics.CommitLimitMiB -gt 0) {
        Write-Host "Выделенная память: $($Data.Metrics.CommittedMiB) / $($Data.Metrics.CommitLimitMiB) МиБ"
    }
    if ($null -ne $Data.Metrics.AvailableRamMiB) { Write-Host "Доступно ОЗУ: $($Data.Metrics.AvailableRamMiB) МиБ" }
    if ($null -ne $Data.Metrics.DiskBytesPerSecond) {
        Write-Host "Суммарная активность дисков: $([Math]::Round($Data.Metrics.DiskBytesPerSecond / 1MB, 2)) МиБ/с"
    }
    if ($null -ne $Data.Metrics.PageFileUsedMiB) {
        Write-Host "Использовано файла подкачки: $($Data.Metrics.PageFileUsedMiB) МиБ"
    }
    Write-Host "Рекомендованный пресет: $($Data.Recommendation.Preset)"
    foreach ($message in $Data.Recommendation.Reasons) { Write-Host "  $message" }
    foreach ($item in $Data.Findings) {
        $label = switch ($item.Evidence) {
            confirmed { 'Подтверждено' }
            review { 'Требует проверки' }
            default { 'Наблюдение' }
        }
        Write-Host "  [$label] $($item.Message)"
    }
    if ($Data.ProbeErrors.Count) { Write-Host "Часть данных недоступна. Недоступных замеров: $($Data.ProbeErrors.Count)." }
}

function Get-YtfPlanStatus($Item) {
    switch ($Item.Status) {
        ready {
            if (-not $Item.Target.Exists) { 'готово к отключению' }
            else { 'готово к применению' }
        }
        'already-set' { 'уже настроено' }
        'not-present' { Get-YtfUiStatus $Item.Status }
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
        'no-service-io-evidence' { 'нет подтверждённого чтения процесса службы' }
        'service-shared-process' { 'нагрузка общего процесса не может быть отнесена к одной службе' }
        'session-unavailable' { 'нужен интерактивный сеанс Windows' }
        'unsupported-edition' { 'редакция Windows не поддерживается политикой' }
        'policy-contract-unavailable' { 'точное имя параметра не подтверждено локальной ADMX' }
        'requires-sleeping-tabs' { 'сначала включите политику спящих вкладок' }
        'defender-unavailable' { 'параметр плановой проверки недоступен' }
        'scheduled-candidate-unavailable' { 'не найдено ровно одно подходящее задание текущего пользователя' }
        'scheduled-task-running' { 'задание выполняется' }
        'startup-folder-unavailable' { 'папка автозагрузки недоступна или перенаправлена' }
        'shortcut-unavailable-or-conflict' { Get-YtfUiStatus $Item.Status }
        'not-on-laptop-ac' { 'питание ноутбука от сети не подтверждено' }
        'battery-unavailable' { 'аккумулятор не обнаружен' }
        'not-on-battery' { 'работа от аккумулятора не подтверждена' }
        default { 'пропуск по совместимости' }
    }
}

function Show-YtfPlan($Plan) {
    $ready = @($Plan | Where-Object { $_.Status -eq 'ready' -and $_.Relevant }).Count
    Write-Host "Доступно: $ready из $(@($Plan).Count)"
    foreach ($group in $Plan | Group-Object { $_.Rule.Category }) {
        Write-Host ''
        Write-Host $group.Name
        foreach ($item in $group.Group) {
            $risk = if ($item.Rule.Risk -eq 'conditional') { 'по согласию' } else { 'низкий риск' }
            $level = if ($item.Rule.Access -eq 'Administrator') { 'администратор' } else { 'текущий пользователь' }
            Write-Host "  $($item.Rule.Name) [$risk; $level; $(Get-YtfPlanStatus $item)]"
            Write-Host "  $($item.Rule.Benefit). $($item.Rule.Caveat)"
            if ($item.Reason) { Write-Host "  $($item.Reason)" }
        }
    }
}

function Select-YtfPlan($Plan, [switch]$AllowCancel, [switch]$UseRecommendations) {
    $rows = @($Plan | Where-Object { $_.Status -eq 'ready' -and $_.Relevant })
    if (-not $rows.Count) { Show-YtfPlan $Plan; return }
    $selected = @{}
    for ($i = 0; $i -lt $rows.Count; $i++) { $selected[$i] = [bool]($rows[$i].Suggested -or ($UseRecommendations -and $rows[$i].Recommended)) }
    $categories = @('Все', 'Рекомендованные', 'Выбранные') + @($rows | ForEach-Object { $_.Rule.Category } | Select-Object -Unique)
    $filter = 0
    $position = 0
    try {
        if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { throw 'no-console' }
        while ($true) {
            $category = $categories[$filter]
            $visible = @(
                for ($i = 0; $i -lt $rows.Count; $i++) {
                    if ($filter -eq 0 -or ($filter -eq 1 -and $rows[$i].Recommended) -or
                        ($filter -eq 2 -and $selected[$i]) -or ($filter -ge 3 -and $rows[$i].Rule.Category -eq $category)) { $i }
                }
            )
            if ($position -ge $visible.Count) { $position = [Math]::Max(0, $visible.Count - 1) }
            Clear-Host
            $pageSize = [Math]::Max(4, [Math]::Min(10, [Console]::WindowHeight - 12))
            $start = [int]([Math]::Floor($position / $pageSize) * $pageSize)
            $end = [Math]::Min($visible.Count, $start + $pageSize)
            $count = @($selected.Values | Where-Object { $_ }).Count
            Write-Host "YehorSetup | $category | показано $($visible.Count) из $($rows.Count) | выбрано всего $count"
            for ($line = $start; $line -lt $end; $line++) {
                $i = $visible[$line]
                $cursor = if ($position -eq $line) { '>' } else { ' ' }
                $check = if ($selected[$i]) { 'x' } else { ' ' }
                $risk = if ($rows[$i].Rule.Risk -eq 'conditional') { ' (согласие)' } else { '' }
                $recommendation = if ($rows[$i].Recommended) { ' [рекомендуется]' } else { '' }
                Write-Host "$cursor [$check] $($rows[$i].Rule.Category) | $($rows[$i].Rule.Name)$risk$recommendation"
            }
            if ($visible.Count) {
                $activeRow = $rows[$visible[$position]]
                $access = if ($activeRow.Rule.Access -eq 'Administrator') { 'Нужны права администратора.' } else { 'Текущий пользователь.' }
                Write-Host "$access $($activeRow.Rule.Caveat)"
                if ($activeRow.Reason) { Write-Host $activeRow.Reason }
            } else { Write-Host 'В этом фильтре нет действий.' }
            Write-Host 'Tab — фильтр  ↑/↓ и PgUp/PgDn — навигация  Пробел — выбор  Enter — полный план  Esc — отмена'
            switch ([Console]::ReadKey($true).Key) {
                Tab { $filter = ($filter + 1) % $categories.Count; $position = 0 }
                UpArrow { if ($visible.Count) { $position = ($position + $visible.Count - 1) % $visible.Count } }
                DownArrow { if ($visible.Count) { $position = ($position + 1) % $visible.Count } }
                PageUp { $position = [Math]::Max(0, $position - $pageSize) }
                PageDown { $position = [Math]::Max(0, [Math]::Min($visible.Count - 1, $position + $pageSize)) }
                Spacebar { if ($visible.Count) { $i = $visible[$position]; $selected[$i] = -not $selected[$i] } }
                Enter {
                    for ($i = 0; $i -lt $rows.Count; $i++) { if ($selected[$i]) { $rows[$i] } }
                    return
                }
                Escape { if ($AllowCancel) { return 'cancelled' }; return }
            }
        }
    } catch {
        for ($i = 0; $i -lt $rows.Count; $i++) { Write-Host "$($i + 1). $($rows[$i].Rule.Category) | $($rows[$i].Rule.Name)" }
        $defaults = @(for ($i = 0; $i -lt $rows.Count; $i++) { if ($selected[$i]) { [string]($i + 1) } })
        $answer = Read-Host "Номера через запятую. Enter оставляет [$($defaults -join ', ')], 0 без настроек, X для отмены"
        if ($AllowCancel -and $answer -eq 'X') { return 'cancelled' }
        $numbers = if ($answer) { $answer -split '\s*,\s*' } elseif ($UseRecommendations) { $defaults }
        for ($i = 0; $i -lt $rows.Count; $i++) { if ([string]($i + 1) -in $numbers) { $rows[$i] } }
    }
}

function Show-YtfRun($Report) {
    Write-YtfConsoleLine "Отчёт YehorTools | $($Report.Version) | Windows $($Report.Platform.Build) $($Report.Platform.Architecture)"
    Write-Host "Применено: $(@($Report.Operations | Where-Object Status -eq 'applied').Count) из $(@($Report.Operations).Count)"
    foreach ($operation in $Report.Operations) {
        Write-YtfStatusLine "$($operation.Id): $(Get-YtfUiStatus $operation.Status) | $(Get-YtfUiStatus $operation.Code)" $operation.Status
    }
    if ($Report.Details) {
        if ($Report.Details.Outcome -eq 'cancelled') { Write-Host 'Оставшиеся действия отменены.' }
        foreach ($finding in $Report.Details.Findings) { Write-Host "  $($finding.Message)" }
        if ($Report.Details.Maintenance) {
            $maintenance = $Report.Details.Maintenance
            Write-YtfStatusLine "Обслуживание: $($maintenance.Drive) $(Get-YtfUiStatus $maintenance.Action) | $(Get-YtfUiStatus $maintenance.Status) | $(Get-YtfUiStatus $maintenance.Code)" $maintenance.Status
        }
        foreach ($app in $Report.Details.Applications) {
            Write-YtfStatusLine "$($app.Id): $(Get-YtfUiStatus $app.Status) | $(Get-YtfUiStatus $app.Code)" $app.Status
        }
        if ($Report.Details.PendingReboot -or @($Report.Details.Applications | Where-Object Status -eq 'waiting-reboot').Count) {
            Write-YtfConsoleLine 'Ожидается перезагрузка Windows.' Yellow
        }
    }
    if ($Report.Metrics) {
        Write-Host 'Изменения показателей за время сеанса зависят от текущей нагрузки.'
        $metrics = if ($Report.Metrics -is [Collections.IDictionary]) { [pscustomobject]$Report.Metrics } else { $Report.Metrics }
        foreach ($entry in $metrics.PSObject.Properties) {
            $value = $entry.Value
            if ($null -ne $value.Delta) {
                $note = if ($value.Evidence -eq 'partial-sample') { ' | неполная выборка' }
                Write-Host "  $($entry.Name): $($value.Before) → $($value.After) (Δ $($value.Delta))$note"
            }
        }
    }
    if ($Report.ExpectedEffects.Count) {
        Write-Host 'Ожидаемые эффекты выбранных настроек'
        foreach ($effect in $Report.ExpectedEffects) { Write-Host "  $effect" }
    }
    Write-Host 'Для проверки визуальных изменений выйдите из учётной записи и войдите снова.'
}
