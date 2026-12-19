function Save-YtfWizard([string]$Path, $Session) {
    Save-YtfJson $Path $Session 256KB
}

function New-YtfWizardSession($Platform, [string]$Owner, [string]$Revision, [string]$Preset, [string]$Purpose,
    [string]$Library, [object[]]$Selection, [object[]]$Applications, $Before) {
    $families = @{}
    foreach ($app in $Applications) {
        if ($families.ContainsKey($app.family)) { throw 'Выберите одну программу каждой категории.' }
        $families[$app.family] = $true
    }
    [pscustomobject]@{
        Schema = 1; Version = '0.1.0-alpha.6'; Id = [guid]::NewGuid().ToString('N'); Owner = $Owner; Revision = $Revision
        StartedUtc = [DateTime]::UtcNow.ToString('o'); Arch = $Platform.Architecture; Build = $Platform.Build
        Preset = $Preset; Purpose = $Purpose; Library = [IO.Path]::GetFullPath($Library)
        Phase = 'Prepared'; Before = $Before; Operations = @(); ReportId = [guid]::NewGuid().ToString()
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
    if ($session.Schema -ne 1 -or $session.Version -ne '0.1.0-alpha.6' -or $session.Owner -cne $Owner -or $session.Revision -cne $Revision -or
        $session.Arch -cne $Platform.Architecture -or $session.Build -ne $Platform.Build -or
        $session.Id -notmatch '^[0-9a-f]{32}$' -or $session.ReportId -notmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' -or
        $session.Phase -notin 'Prepared','Optimizing','Installing','Measuring','Complete','Cancelled' -or
        $session.Preset -notin 'Standard','Lightweight','Legacy','Custom' -or $session.Purpose -notin 'General','Media','Office','Gaming' -or
        -not [IO.Path]::IsPathRooted($session.Library) -or $session.Rules -isnot [array] -or $session.Apps -isnot [array] -or
        $session.Rules.Count -gt 100 -or $session.Apps.Count -gt 50 -or $session.Operations -isnot [array]) {
        throw 'Журнал мастера не соответствует пользователю, Windows или версии продукта.'
    }
    foreach ($app in $session.Apps) {
        if ($app.Id -notmatch '^[a-z0-9-]+$' -or $app.Hash -notmatch '^[0-9a-f]{64}$' -or
            $app.Status -notin 'pending','running','ok','error','skipped') { throw 'Неверная запись пакета в журнале мастера.' }
    }
    if (@($session.Apps | ForEach-Object Id | Select-Object -Unique).Count -ne $session.Apps.Count -or
        @($session.Rules | ForEach-Object Id | Select-Object -Unique).Count -ne $session.Rules.Count) { throw 'Повторяющиеся записи в журнале мастера.' }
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
            $Session.Operations = @(
                foreach ($saved in $Session.Rules) {
                    $entry = @($existing[0].Entries | Where-Object Id -eq $saved.Id)
                    if ($entry.Count -eq 1 -and $entry[0].Status -eq 'applied') {
                        [pscustomobject]@{ Id = $saved.Id; Status = 'applied'; Code = 'verified' }
                    } else {
                        [pscustomobject]@{ Id = $saved.Id; Status = 'skipped'; Code = 'ineligible' }
                    }
                }
            )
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
        $Session.Phase = 'Installing'
        Save-YtfWizard $Path $Session
    }
    if ($Session.Phase -eq 'Installing') {
        foreach ($item in $Session.Apps) {
            if ($item.Status -notin 'pending','running') { continue }
            $app = @($Catalog | Where-Object id -eq $item.Id) | Select-Object -First 1
            if (-not $app -or $app.variants.($Session.Arch).sha256 -cne $item.Hash) {
                $item.Status = 'skipped'
                $item.Code = 'package-changed'
            } elseif ($item.Status -eq 'running' -and (& $Services.Detect $app $Session)) {
                $item.Status = 'ok'
                $item.Code = 'found-after-interruption'
            } elseif ($item.Status -eq 'running' -and -not (& $Services.Retry $app)) {
                $item.Status = 'skipped'
                $item.Code = 'retry-declined'
            } else {
                $item.Status = 'running'
                Save-YtfWizard $Path $Session
                $result = & $Services.Install $app $Session
                $item.Status = $result.Status
                $item.Code = $result.Code
            }
            Write-Host "$($item.Id) | $($item.Status) | $($item.Code)"
            Save-YtfWizard $Path $Session
        }
        $Session.Phase = 'Measuring'
        Save-YtfWizard $Path $Session
    }
    $report = $null
    $reportPath = Join-Path $SetupState "result-$($Session.ReportId).json"
    if ([IO.File]::Exists($reportPath)) {
        if ((Get-Item -LiteralPath $reportPath).Length -gt 64KB) { throw 'Неверный размер отчёта мастера.' }
        $report = Get-Content -LiteralPath $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($report.Id -cne $Session.ReportId -or $report.Details.SessionId -cne $Session.Id -or $report.Revision -cne $Session.Revision) {
            throw 'Отчёт не соответствует журналу мастера.'
        }
    } else {
        $after = & $Services.Measure $Session
        $extra = [ordered]@{
            SessionId = $Session.Id; Preset = $Session.Preset; Purpose = $Session.Purpose
            Applications = @($Session.Apps | Select-Object Id,Status,Code)
            StartedUtc = $Session.StartedUtc
        }
        $report = Save-YtfRun $SetupState $Platform $Session.Before $after $Session.Operations $Session.Revision -Details $extra -ReportId $Session.ReportId
    }
    $Session.Phase = 'Complete'
    Save-YtfWizard $Path $Session
    return $report
}

function Start-YtfWizard([string]$State, [string]$Library, $Platform, [string]$Revision, $Catalog, [scriptblock]$SelectApps) {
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
            Write-Host "Незавершённая настройка | $($session.Phase) | $($session.Purpose)"
            Write-Host ("Настройки: " + ($session.Rules.Id -join ', '))
            Write-Host ("Программы: " + ($session.Apps.Id -join ', '))
            $choice = Read-Host 'Введите 1 для продолжения, 2 для отмены оставшихся операций или Enter для выхода'
            if ($choice -eq '2') {
                $session.Phase = 'Cancelled'
                Save-YtfWizard $path $session
                Write-Host 'Остаток отменён. Выполненные настройки доступны в истории, установленные программы сохраняются.'
                return
            }
            if ($choice -ne '1') { return }
        } else {
            $preferences = Get-YtfPreferences $setupState
            $diagnostics = Get-YtfDiagnostics $Platform $preferences.Purpose
            $purpose = $preferences.Purpose
            if ($purpose -eq 'General' -and $diagnostics.PurposeHint.Purpose -in 'Media','Office','Gaming') {
                $purpose = $diagnostics.PurposeHint.Purpose
                Write-Host "Обнаружен профиль $purpose. $($diagnostics.PurposeHint.Evidence -join ", ")"
            }
            Show-YtfDiagnostics $diagnostics
            Write-Host '[1] General  [2] Media  [3] Office  [4] Gaming'
            $requested = Read-Host "Назначение. Enter оставляет $purpose"
            switch ($requested) { '1' { $purpose = 'General' }; '2' { $purpose = 'Media' }; '3' { $purpose = 'Office' }; '4' { $purpose = 'Gaming' } }
            $preset = $preferences.Preset
            $recommended = (Get-YtfRecommendation $diagnostics $purpose).Preset
            if ($preset -eq 'Auto') { $preset = $recommended }
            Write-Host '[1] Standard  [2] Lightweight  [3] Legacy  [4] Custom  [5] По диагностике'
            $chosen = Read-Host "Пресет. Enter оставляет $preset"
            switch ($chosen) { '1' { $preset = 'Standard' }; '2' { $preset = 'Lightweight' }; '3' { $preset = 'Legacy' }; '4' { $preset = 'Custom' }; '5' { $preset = $recommended } }
            $diagnostics.Recommendation = Get-YtfRecommendation $diagnostics $purpose
            $adapter = New-YtfAdapter
            $cachedPlan = @(New-YtfPlan $Platform $preset $purpose $adapter $diagnostics)
            $candidate = @(Select-YtfPlan $cachedPlan -AllowCancel)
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
            $apps = @(& $SelectApps $Catalog $preset $purpose)
            if ($apps -contains 'cancelled') { return }
            if (-not ($selection.Count + $apps.Count)) { Write-Host 'Действия не выбраны.'; return }
            if ($selection.Count) { Show-YtfPlan $selection }
            foreach ($app in $apps) {
                Write-Host "$($app.name) $($app.version) | $($app.kind) | $([Math]::Round($app.variants.($Platform.Architecture).bytes / 1MB, 1)) МиБ"
            }
            Write-Host "Загрузки и портативные программы: $Library. MSI Firefox и LibreOffice используют системную папку."
            Write-Host 'Установки программ удаляются отдельно через Windows или удалением портативной копии. Откат YehorSetup восстанавливает настройки Windows.'
            if ((Read-Host 'Введите 1 для подтверждения всего плана') -ne '1') { return }
            $session = New-YtfWizardSession $Platform $owner $Revision $preset $purpose $Library $selection $apps $diagnostics.Metrics
            Save-YtfWizard $path $session
        }
        if (-not $diagnostics -and $session.Phase -in 'Prepared','Optimizing') { $diagnostics = Get-YtfDiagnostics $Platform $session.Purpose }
        if (-not $adapter) { $adapter = New-YtfAdapter }
        $services = @{
            Plan = { param($run) if ($null -ne $cachedPlan) { $cachedPlan } else { New-YtfPlan $Platform $run.Preset $run.Purpose $adapter $diagnostics } }
            Detect = { param($app,$run) Find-YtfApplication $app $run.Library $run.Arch }
            Install = { param($app,$run) Install-YtfApplication $app $run.Library $Platform }
            Retry = { param($app) (Read-Host "Установка $($app.name) прервалась. Введите 1, если хотите повторить") -eq '1' }
            Measure = { param($run) (Get-YtfDiagnostics $Platform $run.Purpose).Metrics }
        }
        $report = Resume-YtfWizard $session $path $setupState $Platform $adapter $Catalog $services
        if ($report) { Show-YtfRun $report }
    } finally { $lock.Dispose() }
}
