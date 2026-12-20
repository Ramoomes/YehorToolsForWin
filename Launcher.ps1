#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^[a-f0-9]{40}$')][string]$Revision = ('0' * 40),
    [switch]$SelfTest,
    [switch]$Wizard,
    [string]$StateRoot,
    [uri]$GatewayUri = 'https://yehortools-gateway.ordo-bot.workers.dev'
)
$ErrorActionPreference = 'Stop'
$version = '0.1.0-rc.1'
if (-not $GatewayUri.IsAbsoluteUri -or $GatewayUri.Scheme -ne 'https' -or -not $GatewayUri.Host -or
    $GatewayUri.AbsolutePath -ne '/' -or $GatewayUri.UserInfo -or $GatewayUri.Query -or $GatewayUri.Fragment) {
    throw 'Адрес шлюза должен быть HTTPS-адресом без пути, параметров и учётных данных.'
}
$gateway = $GatewayUri.GetLeftPart([UriPartial]::Authority)
. (Join-Path $PSScriptRoot 'Catalog/Applications.ps1')
$catalog = @(Read-YtfAppCatalog (Join-Path $PSScriptRoot 'Catalog/apps.json'))
if ($SelfTest) {
    Write-Output "Catalog OK (no installation). Applications: $($catalog.Count)"
    return
}
. (Join-Path $PSScriptRoot 'Setup/Platform.ps1')
. (Join-Path $PSScriptRoot 'Setup/Adapters.ps1')
. (Join-Path $PSScriptRoot 'Setup/Startup.ps1')
$platform = Get-YtfPlatform
$build = $platform.Build
$arch = $platform.Architecture
if (-not $platform.Supported) {
    Write-Host 'Целевая система — Windows 10 x86/x64.' -ForegroundColor Yellow
    return
}
$platform | Add-Member -NotePropertyName IsAdmin -NotePropertyValue (Test-YtfAdmin)
if (-not $StateRoot) { $StateRoot = Join-Path $env:LOCALAPPDATA 'YehorToolsForWin' }
$state = [IO.Path]::GetFullPath($StateRoot)
$pending = Join-Path $state 'Pending'
$root = Join-Path $state 'Library'
$results = New-Object 'System.Collections.Generic.List[object]'
$reportEnabled = $false
Write-Host "YehorToolsForWin $version | Windows 10 $arch (build $build)"
if (-not $Wizard -and $Revision -ne ('0' * 40)) {
    Write-Host 'При согласии новые и ожидающие отчёты каталога попадут в очередь для закрытого GitHub.'
    Write-Host 'В отчёте версия, сборка, разрядность, операции и коды ошибок.'
    $reportEnabled = (Read-Host 'Введите 1 для согласия. Enter — только локальные отчёты') -eq '1'
}
New-Item -ItemType Directory -Path $pending -Force | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
function Add-Result($App,$Action,$Status,$Code) {
    $results.Add([pscustomobject]@{ app=$App; action=$Action; status=$Status; code=$Code })
}
function Find-App($App) { Find-YtfApplication $App $root $arch }
function Select-Apps($Apps, [switch]$Wizard, [string]$Preset = 'Auto', [string]$Purpose = 'General', [string]$LibraryRoot = $root) {
    if ($Apps.Count -eq 0) { return }
    $rows = @(Get-YtfApplicationPlan $Apps $LibraryRoot $platform $Preset $Purpose)
    $chosen = @{}
    for ($i=0; $i -lt $Apps.Count; $i++) {
        $chosen[$i] = if ($Wizard) { $rows[$i].DefaultSelection }
            else { $Apps[$i].group -eq 'basic' -and $rows[$i].Status -eq 'ready' }
    }
    $pos = 0
    try {
        while ($true) {
            Clear-Host
            Write-Host 'YEHORTOOLS — выбор программ'
            for ($i=0; $i -lt $Apps.Count; $i++) {
                $mark = if ($rows[$i].Status -eq 'installed') { '=' } elseif ($rows[$i].Status -ne 'ready') { '!' } elseif ($chosen[$i]) { 'x' } else { ' ' }
                $cursor = if ($i -eq $pos) { '>' } else { ' ' }
                Write-Host "$cursor [$mark] $($Apps[$i].category) | $($Apps[$i].name) $($Apps[$i].version) | $([Math]::Round($rows[$i].Asset.bytes / 1MB, 1)) МиБ | $($rows[$i].Status)$(if ($rows[$i].Recommended) { ' | по профилю' })"
            }
            Write-Host $Apps[$pos].description
            Write-Host $Apps[$pos].requirements
            if ($rows[$pos].ExistingAlternative) { Write-Host ('Уже доступно: ' + $rows[$pos].ExistingAlternative) }
            Write-Host 'Стрелки ↑/↓ — выбор | Пробел — отметить/снять | Enter — готово | Esc — назад'
            $key = [Console]::ReadKey($true).Key
            switch ($key) {
                UpArrow { $pos = ($pos + $Apps.Count - 1) % $Apps.Count }
                DownArrow { $pos = ($pos + 1) % $Apps.Count }
                Spacebar { if ($rows[$pos].Status -eq 'ready') { $chosen[$pos] = -not $chosen[$pos] } }
                Enter { for ($i=0; $i -lt $Apps.Count; $i++) { if ($chosen[$i]) { $Apps[$i] } }; return }
                Escape { if ($Wizard) { return 'cancelled' }; return }
            }
        }
    } catch {
        Write-Host 'Клавиатурное меню недоступно. Введите номера через запятую.'
        for ($i=0; $i -lt $Apps.Count; $i++) { Write-Host "$($i+1). $($Apps[$i].category) | $($Apps[$i].name) | $($rows[$i].Status)" }
        $defaults = @(for ($i=0; $i -lt $Apps.Count; $i++) { if ($chosen[$i]) { [string]($i+1) } })
        $answer = Read-Host "Номера через запятую. Enter оставляет [$($defaults -join ', ')], 0 без программ, X для отмены"
        if ($Wizard -and $answer -eq 'X') { return 'cancelled' }
        $nums = if ($answer) { @($answer -split ',' | ForEach-Object { $_.Trim() }) } else { $defaults }
        for ($i=0; $i -lt $Apps.Count; $i++) { if ($nums -contains [string]($i+1) -and $rows[$i].Status -eq 'ready') { $Apps[$i] } }
    }
}
function Install-App($App) {
    $result = Install-YtfApplication $App $root $platform
    Write-Host "$($App.name) | $($result.Status) | $($result.Code)"
    Add-Result $App.id 'install' $result.Status $result.Code
}
function Send-Pending {
    if (-not $reportEnabled -or $Revision -eq ('0' * 40)) { return }
    foreach ($file in @(Get-ChildItem -LiteralPath $pending -Filter '*.json' -File | Sort-Object LastWriteTime | Select-Object -First 3)) {
        try {
            if ($file.Length -gt 16384) { continue }
            $body = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
            $queued = $body | ConvertFrom-Json
            $isCatalog = $queued.kind -eq 'catalog'
            $route = if ($isCatalog) { 'setup-report' } else { 'report' }
            $answer = Invoke-RestMethod -Uri "$gateway/$route" -Method Post -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 15 -MaximumRedirection 0
            if ($answer.accepted -ne $true -or ($isCatalog -and $answer.id -cne $queued.id) -or
                (-not $isCatalog -and [int]$answer.issue -lt 1)) { throw 'Missing delivery receipt' }
            Remove-Item -LiteralPath $file.FullName -Force
            Write-Host 'Шлюз подтвердил приём отчёта.'
        } catch {
            $httpCode = 0
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) { $httpCode = [int]$_.Exception.Response.StatusCode }
            if ($httpCode -in 400,409,413,415) {
                $rejected = Join-Path $state 'Rejected'
                New-Item -ItemType Directory -Path $rejected -Force | Out-Null
                Move-Item -LiteralPath $file.FullName -Destination (Join-Path $rejected $file.Name) -ErrorAction Stop
                Write-Host 'Отчёт отклонён шлюзом; сохранён локально для проверки.'
                continue
            }
            Write-Host 'Отчёт сохранён локально; отправка повторится при следующем запуске.'
            break
        }
    }
}
function Save-Report {
    if ($results.Count -eq 0) { return }
    $id = [guid]::NewGuid().ToString()
    $report = [ordered]@{ id=$id; version=$version; revision=$Revision; build=$build; arch=$arch; operations=@($results.ToArray() | Select-Object -Last 40) }
    if ($reportEnabled) { $report.kind = 'catalog'; $report.consent = $true }
    $json = $report | ConvertTo-Json -Depth 5
    Set-Content -LiteralPath (Join-Path $state 'LastReport.json') -Value $json -Encoding UTF8
    if ($reportEnabled -and $Revision -ne ('0' * 40)) {
        $part = Join-Path $pending "$id.tmp"
        [IO.File]::WriteAllText($part, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $part -Destination (Join-Path $pending "$id.json")
        Send-Pending
    }
    $results.Clear()
}
function Invoke-YtfWizardFromMenu {
    try {
        foreach ($module in @('Engine','Catalog','Diagnostics','Console','Reports','Maintenance','Wizard')) {
            . (Join-Path $PSScriptRoot "Setup/$module.ps1")
        }
        Start-YtfWizard $state $root $platform $Revision $catalog {
            param($apps,$preset,$purpose,$library)
            Select-Apps $apps -Wizard -Preset $preset -Purpose $purpose -LibraryRoot $library
        }
    } catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
}
try {
    Send-Pending
    if ($Wizard) { Invoke-YtfWizardFromMenu }
    while ($true) {
        Write-Host ''
        Write-Host "YEHORTOOLS | $root"
        Write-Host '[1] Выбрать программы  [2] Запустить программу  [3] Папка библиотеки'
        Write-Host '[4] Отчёты  [5] Оптимизация и обслуживание'
        Write-Host '[6] Комплексная настройка  [7] Быстрая диагностика  [8] История и восстановление'
        Write-Host '[9] Проверить обновление  [С] Настройки  [П] Удалённая помощь  [0] Выход'
        switch (Read-Host 'Выбор') {
            '1' {
                $selected = @(Select-Apps $catalog)
                if ($selected.Count -gt 0) {
                    Write-Host ('Установка: ' + (($selected | ForEach-Object { $_.name }) -join ', '))
                    if ((Read-Host 'Введите 1 для подтверждения') -eq '1') {
                        foreach ($app in $selected) { Install-App $app; Save-Report }
                    }
                }
            }
            '2' {
                for ($i=0; $i -lt $catalog.Count; $i++) { Write-Host "$($i+1). $($catalog[$i].name)" }
                $n = 0
                if ([int]::TryParse((Read-Host 'Номер'),[ref]$n) -and $n -ge 1 -and $n -le $catalog.Count) {
                    $app = $catalog[$n-1]; $exe = Find-App $app
                    if ($exe) { try { Start-Process -FilePath $exe -ErrorAction Stop; Add-Result $app.id 'launch' 'ok' 'process-started' } catch { Add-Result $app.id 'launch' 'error' 'launch-failed' } }
                    else { Write-Host 'Программа не найдена.'; Add-Result $app.id 'launch' 'skipped' 'not-found' }
                    Save-Report
                }
            }
            '3' {
                $new = Read-Host 'Полный путь к папке (Enter — оставить)'
                if ($new -and $new -match '^[A-Za-z]:\\' -and $new -notmatch '[\x00-\x1f"]') {
                    try { $root = [IO.Path]::GetFullPath($new) } catch { Write-Host 'Некорректный путь.' }
                }
            }
            '4' {
                try { & (Join-Path $PSScriptRoot 'YehorSetup.ps1') -Mode Reports -StateRoot (Join-Path $state 'Setup') -ReportPath (Join-Path $state 'LastReport.json') }
                catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
            }
            '5' {
                try { & (Join-Path $PSScriptRoot 'YehorSetup.ps1') -StateRoot (Join-Path $state 'Setup') -Revision $Revision -GatewayUri $GatewayUri }
                catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
            }
            '6' { Invoke-YtfWizardFromMenu }
            '7' {
                try { & (Join-Path $PSScriptRoot 'YehorSetup.ps1') -Mode Diagnose -StateRoot (Join-Path $state 'Setup') -ShowSummary }
                catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
            }
            '8' {
                try { & (Join-Path $PSScriptRoot 'YehorSetup.ps1') -StartPage Recovery -StateRoot (Join-Path $state 'Setup') -Revision $Revision -GatewayUri $GatewayUri }
                catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
            }
            '9' {
                try { & (Join-Path $PSScriptRoot 'YehorSetup.ps1') -Mode CheckUpdate -Revision $Revision -GatewayUri $GatewayUri | Format-List | Out-Host }
                catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
            }
            'С' {
                try { & (Join-Path $PSScriptRoot 'YehorSetup.ps1') -StartPage Preferences -StateRoot (Join-Path $state 'Setup') -Revision $Revision -GatewayUri $GatewayUri }
                catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
            }
            'П' {
                Write-Host 'Откройте «Быструю помощь» через меню Пуск или установите Quick Assist из Microsoft Store.'
                Write-Host 'Передавайте доступ к экрану только человеку, которого знаете. Мастер не устанавливает и не запускает удалённый доступ.'
                if ((Read-Host 'Введите 1, чтобы открыть справку Microsoft') -eq '1') {
                    Start-Process 'https://support.microsoft.com/en-gb/windows/apps/solve-pc-problems-remotely-using-quick-assist'
                }
            }
            '0' { return }
        }
    }
} catch {
    Add-Result 'core' 'session' 'error' 'unexpected'
    Write-Host 'Внутренняя ошибка. Сохраняется технический отчёт.' -ForegroundColor Red
} finally {
    Save-Report
}
