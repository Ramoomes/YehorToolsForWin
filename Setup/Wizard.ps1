function Save-YtfWizard([string]$Path, $Session) {
    Save-YtfJson $Path $Session 256KB
}

function New-YtfWizardSession($Platform, [string]$Owner, [string]$Revision, [string]$Preset, [string]$Purpose,
    [string]$Library, [object[]]$Selection, [object[]]$Applications, $Before, $Maintenance, [string]$BootToken, [object[]]$Findings) {
    $families = @{}
    foreach ($app in $Applications) {
        if ($families.ContainsKey($app.family)) { throw 'Выберите одну программу каждой категории.' }
        $families[$app.family] = $true
    }
    [pscustomobject]@{
        Schema = 2; Version = '0.1.0-rc.2'; Id = [guid]::NewGuid().ToString('N'); Owner = $Owner; Revision = $Revision
        StartedUtc = [DateTime]::UtcNow.ToString('o'); Arch = $Platform.Architecture; Build = $Platform.Build
        Preset = $Preset; Purpose = $Purpose; Library = [IO.Path]::GetFullPath($Library)
        Phase = 'Prepared'; Before = $Before; Operations = @(); ReportId = [guid]::NewGuid().ToString()
        Maintenance = $Maintenance; BootToken = $BootToken
        Findings = @($Findings | Select-Object -First 24 Id,Evidence,Message)
        Rules = @(foreach ($item in $Selection) {
            [pscustomobject]@{ Id = $item.Rule.Id; Revision = $item.Rule.RuleRevision; Before = $item.Current }
        })
        Apps = @(foreach ($app in $Applications) {
            [pscustomobject]@{ Id = $app.id; Hash = $app.variants.($Platform.Architecture).sha256; Status = 'pending'; Code = 'selected' }
        })
    }
}

function Read-YtfWizard([string]$Path, $Platform, [string]$Owner, [string]$Revision) {
    if (-not [IO.File]::Exists($Path)) { return }
    if ((Get-Item -LiteralPath $Path).Length -gt 256KB) { throw 'Журнал мастера превышает предел.' }
    $session = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    $recognized = ($session.Schema -eq 1 -and $session.Version -ceq '0.1.0-alpha.6') -or
        ($session.Schema -eq 2 -and $session.Version -cin '0.1.0-rc.1','0.1.0-rc.2')
    if (-not $recognized -or $session.Owner -cne $Owner -or
        $session.Arch -cne $Platform.Architecture -or $session.Build -ne $Platform.Build -or
        $session.Id -notmatch '^[0-9a-f]{32}$' -or $session.ReportId -notmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' -or
        $session.Phase -notin 'Prepared','Optimizing','Maintaining','Installing','Measuring','Complete','Cancelled' -or
        $session.Preset -notin 'Standard','Lightweight','Legacy','Custom' -or $session.Purpose -notin 'General','Media','Office','Gaming' -or
        -not [IO.Path]::IsPathRooted($session.Library) -or $session.Rules -isnot [array] -or $session.Apps -isnot [array] -or
        $session.Rules.Count -gt 100 -or $session.Apps.Count -gt 50 -or $session.Operations -isnot [array]) {
        throw 'Журнал мастера не соответствует пользователю, Windows или версии продукта.'
    }
    foreach ($app in $session.Apps) {
        if ($app.Id -notmatch '^[a-z0-9-]+$' -or $app.Hash -notmatch '^[0-9a-f]{64}$' -or
            $app.Status -notin 'pending','downloading','running','waiting-reboot','ok','error','skipped') { throw 'Неверная запись пакета в журнале мастера.' }
    }
    if (@($session.Apps | ForEach-Object Id | Select-Object -Unique).Count -ne $session.Apps.Count -or
        @($session.Rules | ForEach-Object Id | Select-Object -Unique).Count -ne $session.Rules.Count) { throw 'Повторяющиеся записи в журнале мастера.' }
    $maintenance = $session.Maintenance
    if ($maintenance -and ($maintenance.Drive -notmatch '^[A-Za-z]$' -or -not $maintenance.VolumeId -or -not $maintenance.DiskId -or
        $maintenance.Action -notin 'Defrag','ReTrim' -or $maintenance.Status -notin 'pending','running','ok','error','skipped')) {
        throw 'Неверная запись обслуживания в журнале мастера.'
    }
    $session | Add-Member -NotePropertyName DifferentRelease -NotePropertyValue (
        $session.Version -ne '0.1.0-rc.2' -or $session.Revision -cne $Revision) -Force
    return $session
}

function Resume-YtfWizard($Session, [string]$Path, [string]$SetupState, $Platform, $Adapter, $Catalog, $Services) {
    if ($Session.Phase -in 'Complete','Cancelled') { return }
    if ($Session.Phase -in 'Prepared','Optimizing') {
        $existing = @((Read-YtfJournal $SetupState $Session.Owner).Transactions | Where-Object Id -eq $Session.Id)
        if ($existing.Count) {
            if (@($existing[0].Entries | Where-Object Status -eq 'pending').Count) {
                Write-Host 'В истории YehorSetup есть незавершённая запись. Восстановите её и вернитесь в мастер.'
                return
            }
            $Session.Operations = @(Get-YtfWizardTransactionOperations $existing[0] $Session.Rules)
        } elseif ($Session.Rules.Count) {
            $Session.Phase = 'Optimizing'
            Save-YtfWizard $Path $Session
            $plan = @(& $Services.Plan $Session)
            $selection = @(
                foreach ($saved in $Session.Rules) {
                    $row = @($plan | Where-Object { $_.Rule.Id -eq $saved.Id })
                    if ($row.Count -eq 1 -and $row[0].Status -eq 'ready' -and $row[0].Relevant -and
                        $row[0].Rule.RuleRevision -eq $saved.Revision -and (Test-YtfSameState $row[0].Current $saved.Before)) {
                        $row[0]
                    }
                }
            )
            $Session.Operations = @(
                foreach ($saved in $Session.Rules) {
                    if ($saved.Id -notin @($selection | ForEach-Object { $_.Rule.Id })) {
                        [pscustomobject]@{ Id = $saved.Id; Status = 'skipped'; Code = 'changed-since-preview' }
                    }
                }
                if ($selection.Count) { Invoke-YtfApply $Platform $SetupState $Session.Owner $selection $Adapter -OperationId $Session.Id }
            )
            if (@($Session.Operations | Where-Object Status -eq 'interrupted').Count) {
                Save-YtfWizard $Path $Session
                Write-Host 'Настройка прервана. Откройте историю YehorSetup для восстановления.'
                return
            }
            foreach ($saved in $Session.Rules) {
                if ($saved.Id -notin $Session.Operations.Id) {
                    $Session.Operations += [pscustomobject]@{ Id = $saved.Id; Status = 'skipped'; Code = 'ineligible' }
                }
            }
        }
        $Session.Phase = if ($Session.Maintenance) { 'Maintaining' } else { 'Installing' }
        Save-YtfWizard $Path $Session
    }
    if ($Session.Phase -eq 'Maintaining') {
        $maintenance = $Session.Maintenance
        if ($maintenance.Status -eq 'running') {
            $maintenance.Status = 'skipped'
            $maintenance.Code = 'interrupted-result-unknown'
        } elseif ($maintenance.Status -eq 'pending') {
            $maintenance.Status = 'running'
            Save-YtfWizard $Path $Session
            try {
                & $Services.Maintain $maintenance
                $maintenance.Status = 'ok'
                $maintenance.Code = 'completed'
            } catch {
                $maintenance.Status = 'error'
                $maintenance.Code = 'maintenance-failed'
                Write-Host $_.Exception.Message -ForegroundColor Yellow
            }
        }
        $Session.Phase = 'Installing'
        Save-YtfWizard $Path $Session
    }
    if ($Session.Phase -eq 'Installing') {
        foreach ($item in $Session.Apps) {
            if ($item.Status -notin 'pending','downloading','running','waiting-reboot') { continue }
            $app = @($Catalog | Where-Object id -eq $item.Id) | Select-Object -First 1
            if (-not $app -or $app.variants.($Session.Arch).sha256 -cne $item.Hash) {
                $item.Status = 'skipped'
                $item.Code = 'package-changed'
            } elseif ($item.Status -eq 'waiting-reboot') {
                $now = if ($Services.ReadBoot) { & $Services.ReadBoot }
                $confirmed = if ($now -and -not $Session.BootToken -and $Services.ConfirmReboot) { & $Services.ConfirmReboot }
                if (-not $now -or ($Session.BootToken -eq $now) -or (-not $Session.BootToken -and -not $confirmed)) {
                    Write-Host 'Для проверки этой установки нужна перезагрузка. После неё снова откройте мастер.'
                    return
                }
                $Session.BootToken = $now
                if (& $Services.Detect $app $Session) { $item.Status = 'ok'; $item.Code = 'verified-after-reboot' }
                else { $item.Status = 'error'; $item.Code = 'verify-failed-after-reboot' }
            } elseif ($item.Status -eq 'running' -and (& $Services.Detect $app $Session)) {
                $item.Status = 'ok'
                $item.Code = 'found-after-interruption'
            } elseif ($item.Status -eq 'running' -and -not (& $Services.Retry $app)) {
                $item.Status = 'skipped'
                $item.Code = 'retry-declined'
            } else {
                $item.Status = 'downloading'
                Save-YtfWizard $Path $Session
                $started = {
                    if ($Services.ReadBoot) { $Session.BootToken = & $Services.ReadBoot }
                    $item.Status = 'running'
                    Save-YtfWizard $Path $Session
                }
                $result = & $Services.Install $app $Session $started
                if ($result.Code -eq 'restart-required' -and $Session.BootToken) {
                    $item.Status = 'waiting-reboot'
                    $item.Code = $result.Code
                    Save-YtfWizard $Path $Session
                    Write-Host 'Установщик запросил перезагрузку. После неё снова откройте мастер.'
                    return
                }
                if ($result.Code -eq 'restart-required' -and -not $Session.BootToken) {
                    $item.Status = 'waiting-reboot'
                    $item.Code = 'reboot-state-unavailable'
                    Save-YtfWizard $Path $Session
                    Write-Host 'Установщик запросил перезагрузку. Время запуска Windows недоступно, проверьте программу после перезагрузки.'
                    return
                }
                $item.Status = $result.Status
                $item.Code = $result.Code
                if ($result.Code -eq 'download-failed' -and $Services.PauseDownload) {
                    $item.Status = 'downloading'
                    Save-YtfWizard $Path $Session
                    if (& $Services.PauseDownload $app) { return }
                    $item.Status = 'error'
                }
            }
            Write-YtfStatusLine "$($item.Id) | $(Get-YtfUiStatus $item.Status) | $(Get-YtfUiStatus $item.Code)" $item.Status
            Save-YtfWizard $Path $Session
        }
        $Session.Phase = 'Measuring'
        Save-YtfWizard $Path $Session
    }
    $after = if (-not [IO.File]::Exists((Join-Path $SetupState "result-$($Session.ReportId).json"))) { & $Services.Measure $Session }
    $report = Save-YtfWizardResult $Session $SetupState $Platform $after 'complete'
    $Session.Phase = 'Complete'
    Save-YtfWizard $Path $Session
    return $report
}

function Get-YtfWizardTransactionOperations($Transaction, [object[]]$Rules) {
    foreach ($saved in $Rules) {
        $entry = @($Transaction.Entries | Where-Object Id -eq $saved.Id)
        if ($entry.Count -eq 1 -and $entry[0].Status -eq 'applied') {
            [pscustomobject]@{ Id = $saved.Id; Status = 'applied'; Code = 'verified' }
        } elseif ($entry.Count -eq 1 -and $entry[0].Status -eq 'pending') {
            [pscustomobject]@{ Id = $saved.Id; Status = 'interrupted'; Code = 'recover-before-retry' }
        } else {
            [pscustomobject]@{ Id = $saved.Id; Status = 'skipped'; Code = 'ineligible' }
        }
    }
}

function Save-YtfWizardResult($Session, [string]$SetupState, $Platform, $After, [string]$Outcome) {
    $report = $null
    $reportPath = Join-Path $SetupState "result-$($Session.ReportId).json"
    if ([IO.File]::Exists($reportPath)) {
        if ((Get-Item -LiteralPath $reportPath).Length -gt 64KB) { throw 'Неверный размер отчёта мастера.' }
        $report = Get-Content -LiteralPath $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($report.Id -cne $Session.ReportId -or $report.Details.SessionId -cne $Session.Id -or $report.Revision -cne $Session.Revision) {
            throw 'Отчёт не соответствует журналу мастера.'
        }
    } else {
        $extra = [ordered]@{
            SessionId = $Session.Id; Preset = $Session.Preset; Purpose = $Session.Purpose
            Applications = @($Session.Apps | Select-Object Id,Status,Code)
            PlannedRules = @($Session.Rules | ForEach-Object Id)
            Findings = @($Session.Findings | Select-Object -First 24 Id,Evidence,Message)
            PendingReboot = [bool](@($Session.Apps | Where-Object Status -eq 'waiting-reboot').Count)
            Maintenance = $(if ($Session.Maintenance) { $Session.Maintenance | Select-Object Drive,Action,Status,Code })
            StartedUtc = $Session.StartedUtc; Outcome = $Outcome
        }
        $report = Save-YtfRun $SetupState $Platform $Session.Before $after $Session.Operations $Session.Revision -Details $extra -ReportId $Session.ReportId
    }
    return $report
}

function Get-YtfWizardEstimate([object[]]$Applications, [object[]]$Selection, $Maintenance, [string]$Architecture) {
    $downloads = 0L
    $library = 0L
    $system = 0L
    $installerCount = 0
    foreach ($app in $Applications) {
        $bytes = [long]$app.variants.$Architecture.bytes
        $downloads += $bytes
        if ($app.kind -eq 'zip') { $library += 3 * $bytes }
        else {
            $library += $bytes
            $system += [long]$app.systemMiB * 1MB
            $installerCount++
        }
    }
    if ($Applications.Count) { $library += 32MB }
    [pscustomobject]@{
        DownloadBytes = $downloads; LibraryBytes = $library; SystemBytes = $system
        InstallerCount = $installerCount
        RequiresAdmin = [bool]($installerCount -or $Maintenance -or @($Selection | Where-Object { $_.Rule.Access -eq 'Administrator' }).Count)
        ConditionalCount = @($Selection | Where-Object { $_.Rule.Risk -eq 'conditional' }).Count
    }
}

function Test-YtfWizardSpace($Estimate, [long]$LibraryFree, [long]$SystemFree, [bool]$SameVolume) {
    if ($SameVolume) { return ($LibraryFree -ge ($Estimate.LibraryBytes + $Estimate.SystemBytes)) }
    return ($LibraryFree -ge $Estimate.LibraryBytes -and $SystemFree -ge $Estimate.SystemBytes)
}

function Start-YtfWizard([string]$State, [string]$Library, $Platform, [string]$Revision, $Catalog, [scriptblock]$SelectApps, [switch]$CanElevate) {
    if ($Platform.Build -ne 19045) { throw 'Комплексный мастер предназначен для Windows 10 22H2 (сборка 19045).' }
    $setupState = Join-Path $State 'Setup'
    [void][IO.Directory]::CreateDirectory($State)
    [void][IO.Directory]::CreateDirectory($setupState)
    $owner = Get-YtfOwner
    try { $lock = [IO.File]::Open((Join-Path $State 'wizard.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [IO.IOException] { throw 'Мастер уже работает с этой папкой.' }
    try {
        $path = Join-Path $State 'wizard-active.json'
        $session = Read-YtfWizard $path $Platform $owner $Revision
        $cachedPlan = $null
        $adapter = $null
        $diagnostics = $null
        if ($session -and $session.Phase -notin 'Complete','Cancelled') {
            Write-YtfConsoleLine "Незавершённая настройка | $(Get-YtfUiStatus $session.Phase) | $($session.Purpose)"
            Write-Host ("Настройки: " + ($session.Rules.Id -join ', '))
            Write-Host ("Программы: " + ($session.Apps.Id -join ', '))
            $choice = Read-Host 'Введите 1 для продолжения, 2 для отмены оставшихся операций или Enter для выхода'
            if ($choice -eq '2') {
                if ($session.Phase -in 'Prepared','Optimizing') {
                    $transaction = @((Read-YtfJournal $setupState $session.Owner).Transactions | Where-Object Id -eq $session.Id)
                    if ($transaction.Count) { $session.Operations = @(Get-YtfWizardTransactionOperations $transaction[0] $session.Rules) }
                }
                $report = Save-YtfWizardResult $session $setupState $Platform $null 'cancelled'
                $session.Phase = 'Cancelled'
                Save-YtfWizard $path $session
                Show-YtfRun $report
                Write-Host 'Остаток отменён. Выполненные настройки доступны в истории, установленные программы сохраняются.'
                return
            }
            if ($choice -ne '1') { return }
            if ($session.DifferentRelease) { throw 'Продолжите этот план из исходного выпуска или отмените остаток в текущем мастере.' }
            if (-not $Platform.IsAdmin) {
                $adminRules = @(Get-YtfRules | Where-Object Access -eq 'Administrator' | ForEach-Object Id)
                $adminApps = @($Catalog | Where-Object { $_.kind -in 'msi','exe' } | ForEach-Object id)
                $pendingAdmin = ($session.Phase -in 'Prepared','Optimizing','Maintaining' -and $session.Maintenance) -or
                    ($session.Phase -in 'Prepared','Optimizing' -and @($session.Rules | Where-Object Id -in $adminRules).Count) -or
                    @($session.Apps | Where-Object { $_.Status -in 'pending','downloading','running' -and $_.Id -in $adminApps }).Count
                if ($pendingAdmin) {
                    Write-YtfConsoleLine 'Для продолжения сохранённого плана нужны права администратора.' Yellow
                    if ($CanElevate -and (Read-Host 'А — открыть мастер через UAC. Enter — выйти') -in 'А','A') { return 'elevate' }
                    return
                }
            }
        } else {
            $preferences = Get-YtfPreferences $setupState
            Write-YtfWizardStage 1 'Диагностика'
            $diagnostics = Get-YtfDiagnostics $Platform $preferences.Purpose
            $purpose = $preferences.Purpose
            if ($purpose -eq 'General' -and $diagnostics.PurposeHint.Purpose -in 'Media','Office','Gaming') {
                $purpose = $diagnostics.PurposeHint.Purpose
                Write-Host "Обнаружен профиль $purpose. $($diagnostics.PurposeHint.Evidence -join ", ")"
            }
            Show-YtfDiagnostics $diagnostics
            Write-YtfWizardStage 2 'Назначение компьютера'
            Write-Host '[1] General  [2] Media  [3] Office  [4] Gaming'
            $requested = Read-Host "Назначение. Enter оставляет $purpose"
            switch ($requested) { '1' { $purpose = 'General' }; '2' { $purpose = 'Media' }; '3' { $purpose = 'Office' }; '4' { $purpose = 'Gaming' } }
            $preset = $preferences.Preset
            $recommended = (Get-YtfRecommendation $diagnostics $purpose).Preset
            if ($preset -eq 'Auto') { $preset = $recommended }
            Write-YtfWizardStage 3 'Профиль оптимизации'
            Write-Host '[1] Standard  [2] Lightweight  [3] Legacy  [4] Custom  [5] По диагностике'
            $chosen = Read-Host "Пресет. Enter оставляет $preset"
            switch ($chosen) { '1' { $preset = 'Standard' }; '2' { $preset = 'Lightweight' }; '3' { $preset = 'Legacy' }; '4' { $preset = 'Custom' }; '5' { $preset = $recommended } }
            $diagnostics.Recommendation = Get-YtfRecommendation $diagnostics $purpose
            $adapter = New-YtfAdapter
            $cachedPlan = @(New-YtfPlan $Platform $preset $purpose $adapter $diagnostics)
            Write-YtfWizardStage 4 'Настройки Windows'
            $lockedRules = @($cachedPlan | Where-Object { $_.Status -eq 'requires-admin' -and $_.Relevant }).Count
            if ($lockedRules) { Write-YtfConsoleLine "Действий с ограниченным доступом: $lockedRules" Yellow }
            $candidate = @(Select-YtfPlan $cachedPlan -AllowCancel -UseRecommendations)
            if ($candidate -contains 'cancelled') { return }
            $selection = @(
                foreach ($item in $candidate) {
                    if ($item.Rule.Risk -eq 'conditional') {
                        Write-Host "$($item.Rule.Name). $($item.Rule.Caveat)"
                        if ((Read-Host 'Введите 1 для согласия на это действие') -ne '1') { continue }
                    }
                    $item
                }
            )
            Write-YtfWizardStage 5 'Обслуживание накопителя'
            $maintenance = Select-YtfWizardMaintenance $Platform $diagnostics $preset
            if (-not $maintenance) { Write-Host 'Обслуживание пропущено.' }
            Write-YtfWizardStage 6 'Программы'
            $Library = Select-YtfWizardLibrary $Library
            $apps = @(& $SelectApps $Catalog $preset $purpose $Library)
            if ($apps -contains 'cancelled') { return }
            Write-YtfWizardStage 7 'Итоговый план'
            $estimate = Get-YtfWizardEstimate $apps $selection $maintenance $Platform.Architecture
            Write-Host "Настройки: $($selection.Count) | Программы: $($apps.Count) | Условные настройки: $($estimate.ConditionalCount)"
            if ($selection.Count) { Show-YtfPlan $selection }
            foreach ($app in $apps) {
                Write-Host "  $($app.name) $($app.version) | $([Math]::Round($app.variants.($Platform.Architecture).bytes / 1MB, 1)) МиБ"
            }
            if ($maintenance) {
                Write-YtfConsoleLine "Обслуживание $($maintenance.Drive): $(Get-YtfUiStatus $maintenance.Action). Автоматического отката нет." Yellow
            }
            if ($apps.Count) {
                Write-Host "Загрузка: $([Math]::Ceiling($estimate.DownloadBytes / 1MB)) МиБ | Библиотека: $Library"
                Write-Host "Ориентир по месту: $([Math]::Ceiling($estimate.LibraryBytes / 1MB)) МиБ в библиотеке, $([Math]::Ceiling($estimate.SystemBytes / 1MB)) МиБ на системном диске."
                Write-Host 'Удаление программ выполняется отдельно. Автоматического отката установок нет.'
                if ($estimate.InstallerCount) { Write-YtfConsoleLine 'Установщик может запросить перезагрузку.' Yellow }
                $libraryDisk = Get-YtfLibraryDisk $Library
                $systemDisk = Get-YtfLibraryDisk $env:SystemRoot
                if (-not (Test-YtfWizardSpace $estimate $libraryDisk.AvailableFreeSpace $systemDisk.AvailableFreeSpace ($libraryDisk.Name -eq $systemDisk.Name))) {
                    throw 'Недостаточно места для выбранных программ. Выберите другой диск или меньше программ.'
                }
            }
            if ($estimate.RequiresAdmin) { Write-Host 'Выбранный план требует прав администратора.' }
            $selectedActions = [bool]($maintenance -or ($selection.Count + $apps.Count))
            if (-not $selectedActions) { Write-Host 'Действия не выбраны.' }
            $prompt = if ($selectedActions) { 'Введите 1 для подтверждения. Enter — выход' } else { 'Enter — выход' }
            if ($CanElevate -and -not $Platform.IsAdmin) {
                Write-YtfConsoleLine 'Для закрытых действий можно заново построить план с правами администратора. Текущий выбор не применяется.' Yellow
                $prompt += ', А — открыть новый мастер через UAC'
            }
            $confirmation = Read-Host $prompt
            if ($CanElevate -and -not $Platform.IsAdmin -and $confirmation -in 'А','A') { return 'elevate' }
            if (-not $selectedActions -or $confirmation -ne '1') { return }
            $session = New-YtfWizardSession $Platform $owner $Revision $preset $purpose $Library $selection $apps $diagnostics.Metrics $maintenance (Get-YtfBootToken) $diagnostics.Findings
            Save-YtfWizard $path $session
        }
        if (-not $diagnostics -and $session.Phase -in 'Prepared','Optimizing') { $diagnostics = Get-YtfDiagnostics $Platform $session.Purpose }
        if (-not $adapter) { $adapter = New-YtfAdapter }
        $services = @{
            Plan = { param($run) if ($null -ne $cachedPlan) { $cachedPlan } else { New-YtfPlan $Platform $run.Preset $run.Purpose $adapter $diagnostics } }
            Detect = { param($app,$run) Find-YtfApplication $app $run.Library $run.Arch }
            Install = { param($app,$run,$started) Install-YtfApplication $app $run.Library $Platform $started }
            Maintain = { param($item) Invoke-YtfVolumeMaintenance $item.Drive -ExpectedPlan $item | Out-Host }
            ReadBoot = { Get-YtfBootToken }
            ConfirmReboot = { (Read-Host 'Введите 1, если Windows была перезагружена после запроса установщика') -eq '1' }
            PauseDownload = { param($app) (Read-Host "Не удалось загрузить $($app.name). Введите 1, чтобы приостановить и продолжить позже. Enter пропускает пакет") -eq '1' }
            Retry = { param($app) (Read-Host "Установка $($app.name) прервалась. Введите 1, если хотите повторить") -eq '1' }
            Measure = { param($run) (Get-YtfDiagnostics $Platform $run.Purpose).Metrics }
        }
        if ($session.Phase -in 'Prepared','Optimizing') { Write-YtfWizardStage 8 'Проверка плана и резервное копирование перед изменениями' }
        Write-YtfWizardStage 9 'Выполнение'
        $report = Resume-YtfWizard $session $path $setupState $Platform $adapter $Catalog $services
        if ($report) { Write-YtfWizardStage 10 'Итоговый отчёт'; Show-YtfRun $report }
    } finally { $lock.Dispose() }
}

function Get-YtfBootToken {
    try {
        (Get-CimInstance Win32_OperatingSystem -Property LastBootUpTime -OperationTimeoutSec 5 -ErrorAction Stop).LastBootUpTime.ToUniversalTime().ToString('o')
    } catch { Write-Verbose 'Время последней загрузки недоступно.' }
}

function Select-YtfWizardLibrary([string]$Default) {
    $defaultDrive = [IO.Path]::GetPathRoot($Default)
    $drives = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady })
    if ($drives.Count -lt 2) { return $Default }
    $defaultDisk = $drives | Where-Object Name -eq $defaultDrive | Select-Object -First 1
    if ($defaultDisk -and $defaultDisk.AvailableFreeSpace -ge 8GB) { return $Default }
    $alternatives = @($drives | Where-Object Name -ne $defaultDrive | Sort-Object AvailableFreeSpace -Descending)
    if (-not $alternatives.Count -or ($defaultDisk -and $alternatives[0].AvailableFreeSpace -le $defaultDisk.AvailableFreeSpace)) { return $Default }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try { $directory = Join-Path 'YehorToolsForWin' ($identity.User.Value + '/Library') }
    finally { $identity.Dispose() }
    Write-Host "Текущая библиотека: $Default"
    for ($i = 0; $i -lt $alternatives.Count; $i++) {
        Write-Host "[$($i + 1)] $($alternatives[$i].Name) — $([Math]::Round($alternatives[$i].AvailableFreeSpace / 1GB, 1)) ГиБ свободно"
    }
    $answer = Read-Host 'Enter — диск с наибольшим запасом, 0 — текущий диск, номер — выбор'
    if (-not $answer) { return (Join-Path $alternatives[0].Name $directory) }
    $selected = 0
    if ([int]::TryParse($answer, [ref]$selected) -and $selected -ge 1 -and $selected -le $alternatives.Count) {
        return (Join-Path $alternatives[$selected - 1].Name $directory)
    }
    return $Default
}

function Select-YtfWizardMaintenance($Platform, $Diagnostics, [string]$Preset) {
    if (-not $Platform.IsAdmin -or $Preset -ne 'Legacy' -or $Diagnostics.Recommendation.DiskWarning -or
        $Diagnostics.Metrics.DiskBytesPerSecond -lt 3MB -or $env:SystemDrive -notmatch '^[A-Za-z]:$') { return }
    try {
        $plan = Get-YtfVolumePlan $env:SystemDrive[0]
        $power = Get-YtfBatteryState
        $mobile = $Diagnostics.ComputerType -eq 'Mobile'
        if ($plan.Action -ne 'Defrag' -or -not $plan.VolumeId -or -not $plan.DiskId -or
            $power -eq 'Offline' -or ($mobile -and $power -ne 'Online')) { return }
        Write-Host 'На системном HDD заметна активность. По короткому замеру причину определить нельзя.'
        if ((Read-Host 'Введите 1 для анализа фрагментации HDD. Это может занять время') -ne '1') { return }
        if (-not (Test-YtfHddDefragRecommended $plan)) {
            Write-Host 'Windows не подтвердила необходимость дефрагментации.'
            return
        }
        Write-Host 'Windows рекомендует дефрагментацию. Она может занять много времени и выполняется без автоматического отката.'
        if ((Read-Host 'Введите 1 только если хотите включить эту операцию в план') -ne '1') { return }
        [pscustomobject]@{ Drive = [string]$plan.Drive; Action = $plan.Action; VolumeId = $plan.VolumeId
            DiskId = $plan.DiskId; RequireAc = $mobile; Status = 'pending'; Code = 'selected' }
    } catch { Write-Verbose $_.Exception.Message }
}
