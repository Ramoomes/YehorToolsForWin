function Save-YtfRun([string]$State, $Platform, $Before, $After, [object[]]$Operations, [string]$Revision, $Details, [ValidatePattern('^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$')][string]$ReportId) {
    $null = [IO.Directory]::CreateDirectory($State)
    $id = if ($ReportId) { $ReportId } else { [guid]::NewGuid().ToString() }
    $report = [pscustomobject]@{
        Id = $id
        Schema = 1
        Version = '0.1.0-rc.2'
        Revision = $Revision
        CreatedUtc = [DateTime]::UtcNow.ToString('o')
        Platform = $Platform
        Operations = $Operations
        Metrics = Compare-YtfMetrics $Before $After
        Method = 'Короткие замеры в одном сеансе. Без контроля нагрузки и повторных замеров после входа причинный прирост не определён.'
        Details = $Details
        ExpectedEffects = @(
            foreach ($result in $Operations) {
                if ($result.Status -eq 'applied') {
                    (Get-YtfRules | Where-Object Id -eq $result.Id).Benefit
                }
            }
        )
    }
    $path = Join-Path $State "result-$id.json"
    Save-YtfJson $path $report 64KB
    Write-Host "Отчёт: $path"
    return $report
}

function ConvertTo-YtfReportEnvelope($Report) {
    $version = if ($Report.Version) { $Report.Version } else { '0.1.0-alpha.3' }
    $oldIds = @('transparency','window-animation','taskbar-animation','game-background-recording')
    $ids = switch ($version) {
        '0.1.0-alpha.3' { $oldIds }
        '0.1.0-alpha.4' { $oldIds + @('edge-startup-boost','edge-background','chrome-background','delivery-no-peers',
                'startup-steam','startup-spotify','power-balanced','power-saver-battery','search-manual-hdd') }
        '0.1.0-alpha.5' { @(Get-YtfRules | Where-Object Introduced -ne 'Alpha6' | ForEach-Object Id) }
        '0.1.0-alpha.6' { (Get-YtfRules).Id }
        '0.1.0-rc.1' { (Get-YtfRules).Id }
        '0.1.0-rc.2' { (Get-YtfRules).Id }
    }
    if (-not $ids -or $null -eq $Report -or $Report.Id -notmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' -or
        $Report.Revision -notmatch '^[a-f0-9]{40}$' -or $Report.Revision -eq ('0' * 40) -or
        $Report.Platform.Architecture -notin @('x86', 'x64') -or $Report.Platform.Build -ne 19045 -or
        $Report.Operations.Count -lt 1 -or $Report.Operations.Count -gt $ids.Count) { throw 'Неподдерживаемый формат отчёта.' }
    $codes = @{
        applied = @('verified')
        skipped = @('ineligible', 'read-failed', 'changed-since-preview', 'already-set')
        interrupted = @('recover-before-retry')
    }
    $ops = @(
        foreach ($item in $Report.Operations) {
            if ($item.Id -notin $ids -or $item.Status -isnot [string] -or
                -not $codes.ContainsKey($item.Status) -or $item.Code -notin $codes[$item.Status]) {
                throw 'Отчёт содержит неизвестную операцию.'
            }
            [ordered]@{ id = $item.Id; status = $item.Status; code = $item.Code }
        }
    )
    return [ordered]@{
        consent = $true
        id = $Report.Id
        revision = $Report.Revision
        version = $version
        arch = $Report.Platform.Architecture
        build = [int]$Report.Platform.Build
        operations = $ops
    }
}

function Get-YtfPreferences([string]$State) {
    $defaults = [pscustomobject]@{ Preset = 'Auto'; Purpose = 'General' }
    $path = Join-Path $State 'preferences.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $defaults }
    try {
        if ((Get-Item -LiteralPath $path).Length -gt 4096) { return $defaults }
        $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($data.Preset -in @('Auto','Standard','Lightweight','Legacy','Custom')) { $defaults.Preset = $data.Preset }
        if ($data.Purpose -in @('General','Media','Office','Gaming')) { $defaults.Purpose = $data.Purpose }
    } catch { Write-Verbose 'Не удалось прочитать предпочтения. Используются начальные значения.' }
    return $defaults
}

function Save-YtfPreferences([string]$State, [string]$Preset, [string]$Purpose) {
    $null = [IO.Directory]::CreateDirectory($State)
    Save-YtfJson (Join-Path $State 'preferences.json') @{ Preset = $Preset; Purpose = $Purpose }
}

function Save-YtfBaseline([string]$State, $Platform, [string]$Owner, $Metrics) {
    $null = [IO.Directory]::CreateDirectory($State)
    $snapshot = [pscustomobject]@{
        Schema = 1; CapturedUtc = [DateTime]::UtcNow.ToString('o')
        Owner = $Owner; Build = $Platform.Build; Arch = $Platform.Architecture; Metrics = $Metrics
    }
    $path = Join-Path $State 'baseline.json'
    Save-YtfJson $path $snapshot
    return $path
}

function Compare-YtfBaseline([string]$State, $Platform, [string]$Owner, $Metrics) {
    $path = Join-Path $State 'baseline.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Сначала сохраните базовый замер.' }
    if ((Get-Item -LiteralPath $path).Length -gt 16384) { throw 'Неверный размер базового замера.' }
    $snapshot = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($snapshot.Schema -ne 1 -or $snapshot.Owner -cne $Owner -or $snapshot.Build -ne $Platform.Build -or
        $snapshot.Arch -cne $Platform.Architecture -or $snapshot.Metrics.Samples -ne $Metrics.Samples -or
        $snapshot.Metrics.SampleIntervalMs -ne $Metrics.SampleIntervalMs) {
        throw 'Базовый замер относится к другой системе, учётной записи или методике.'
    }
    [pscustomobject]@{
        BaselineUtc = $snapshot.CapturedUtc
        CapturedUtc = [DateTime]::UtcNow.ToString('o')
        Method = 'Сравнение двух замеров. Сопоставимую нагрузку между сеансами контролирует пользователь.'
        Metrics = Compare-YtfMetrics $snapshot.Metrics $Metrics
    }
}

function Get-YtfLocalReports([string]$State) {
    if (-not (Test-Path -LiteralPath $State -PathType Container)) { return }
    Get-ChildItem -LiteralPath $State -File -Filter 'result-*.json' |
        Where-Object { $_.Name -match '^result-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.json$' -and
            -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $_.Length -le 64KB } |
        Sort-Object LastWriteTimeUtc -Descending
}

function Show-YtfLocalReports([string]$State, [string]$CatalogReport) {
    $files = @(Get-YtfLocalReports $State | Select-Object -First 20)
    if ($CatalogReport -and (Test-Path -LiteralPath $CatalogReport -PathType Leaf)) {
        Write-Host '[К] Последний отчёт каталога'
    }
    for ($i = 0; $i -lt $files.Count; $i++) {
        Write-Host "$($i + 1). $($files[$i].LastWriteTime) | $($files[$i].Name)"
    }
    if (-not $files.Count -and (-not $CatalogReport -or -not (Test-Path -LiteralPath $CatalogReport -PathType Leaf))) {
        Write-Host 'Отчётов пока нет.'
        return
    }
    if ($files.Count) { Write-Host '[А] Удалить старые отчёты, сохранив 20 последних и отчёт активного мастера' }
    $choice = Read-Host 'Номер или Enter для выхода'
    if ($choice -eq 'А') {
        $protected = $null
        $wizard = Join-Path (Split-Path -Parent $State) 'wizard-active.json'
        if (Test-Path -LiteralPath $wizard -PathType Leaf) {
            if ((Get-Item -LiteralPath $wizard).Length -gt 256KB) { throw 'Не удалось прочитать журнал мастера. Очистка отменена.' }
            $id = (Get-Content -LiteralPath $wizard -Raw -Encoding UTF8 | ConvertFrom-Json).ReportId
            $protected = "result-$id.json"
        }
        $old = @(Get-YtfLocalReports $State | Select-Object -Skip 20 | Where-Object Name -ne $protected)
        if ($old.Count -and (Read-Host "Удалить $($old.Count) старых отчётов? Введите 1") -eq '1') {
            foreach ($file in $old) { Remove-Item -LiteralPath $file.FullName }
        }
        return
    }
    if ($choice -eq 'К' -and $CatalogReport -and (Test-Path -LiteralPath $CatalogReport -PathType Leaf)) {
        if ((Get-Item -LiteralPath $CatalogReport).Length -le 64KB) { Get-Content -LiteralPath $CatalogReport -Encoding UTF8 }
        return
    }
    $index = 0
    if ([int]::TryParse($choice, [ref]$index) -and $index -ge 1 -and $index -le $files.Count) {
        Show-YtfRun (Get-Content -LiteralPath $files[$index - 1].FullName -Raw -Encoding UTF8 | ConvertFrom-Json)
    }
}
