#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^[a-f0-9]{40}$')][string]$Revision = ('0' * 40),
    [switch]$SelfTest,
    [switch]$Wizard,
    [switch]$EnableReports,
    [string]$StateRoot,
    [ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ReleaseProof,
    [uri]$GatewayUri = 'https://yehortools-gateway.ordo-bot.workers.dev'
)
$ErrorActionPreference = 'Stop'
$version = '0.1.0-rc.2'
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
. (Join-Path $PSScriptRoot 'Setup/Console.ps1')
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
if ($EnableReports -and -not $Wizard -and $Revision -ne ('0' * 40)) {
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
            $selectedCount = @($chosen.Values | Where-Object { $_ }).Count
            Write-YtfConsoleLine "YehorTools | Выбор программ | выбрано $selectedCount из $($Apps.Count)"
            for ($i=0; $i -lt $Apps.Count; $i++) {
                $mark = if ($rows[$i].Status -eq 'installed') { '=' } elseif ($rows[$i].Status -ne 'ready') { '!' } elseif ($chosen[$i]) { 'x' } else { ' ' }
                $cursor = if ($i -eq $pos) { '>' } else { ' ' }
                Write-YtfStatusLine "$cursor [$mark] $($Apps[$i].name) $($Apps[$i].version) | $([Math]::Round($rows[$i].Asset.bytes / 1MB, 1)) МиБ | $(Get-YtfUiStatus $rows[$i].Status)$(if ($rows[$i].Recommended) { ' | по профилю' })" $rows[$i].Status
            }
            Write-Host "$($Apps[$pos].category) | $($Apps[$pos].description)"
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
        for ($i=0; $i -lt $Apps.Count; $i++) { Write-Host "$($i+1). $($Apps[$i].category) | $($Apps[$i].name) | $(Get-YtfUiStatus $rows[$i].Status)" }
        $defaults = @(for ($i=0; $i -lt $Apps.Count; $i++) { if ($chosen[$i]) { [string]($i+1) } })
        $answer = Read-Host "Номера через запятую. Enter оставляет [$($defaults -join ', ')], 0 без программ, X для отмены"
        if ($Wizard -and $answer -eq 'X') { return 'cancelled' }
        $nums = if ($answer) { @($answer -split ',' | ForEach-Object { $_.Trim() }) } else { $defaults }
        for ($i=0; $i -lt $Apps.Count; $i++) { if ($nums -contains [string]($i+1) -and $rows[$i].Status -eq 'ready') { $Apps[$i] } }
    }
}
function Install-App($App) {
    $result = Install-YtfApplication $App $root $platform
    Write-YtfStatusLine "$($App.name) | $(Get-YtfUiStatus $result.Status) | $(Get-YtfUiStatus $result.Code)" $result.Status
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
function Start-YtfElevatedWizard {
    if (-not $ReleaseProof -or $platform.IsAdmin) { return }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $configuration = @{
            Directory = $PSScriptRoot; State = $state; Gateway = $gateway
            Revision = $Revision; ManifestHash = $ReleaseProof; Sid = $identity.User.Value
        } | ConvertTo-Json -Compress
    } finally { $identity.Dispose() }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($configuration))
    $template = @'
$ErrorActionPreference = 'Stop'
$settings = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__CONFIGURATION__')) | ConvertFrom-Json
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
try {
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if ($identity.User.Value -cne $settings.Sid -or -not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Для продолжения нужны права администратора той же учётной записи.'
    }
} finally { $identity.Dispose() }
function Assert-ReleasePath([string]$Path) {
    for ($cursor = $Path; $cursor; $cursor = Split-Path -Parent $cursor) {
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Папка перенаправлена.' }
    }
}
$locks = New-Object 'System.Collections.Generic.List[System.IO.FileStream]'
try {
    Assert-ReleasePath $settings.State
    $manifestPath = Join-Path $settings.Directory 'Catalog/release-files.json'
    Assert-ReleasePath $manifestPath
    $stream = [IO.File]::Open($manifestPath, 'Open', 'Read', 'Read')
    $locks.Add($stream)
    if ($stream.Length -gt 16KB -or (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ine $settings.ManifestHash) {
        throw 'Манифест изменился перед повышением прав.'
    }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($entry in $manifest.Files.PSObject.Properties) {
        if ($entry.Name -cnotmatch '^(?:[A-Za-z][A-Za-z0-9-]*/)?[A-Za-z][A-Za-z0-9.-]*\.(?:ps1|json)$') { throw 'Неверный путь в манифесте.' }
        $path = Join-Path $settings.Directory $entry.Name
        Assert-ReleasePath $path
        $stream = [IO.File]::Open($path, 'Open', 'Read', 'Read')
        $locks.Add($stream)
        if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ine $entry.Value) {
            throw "Файл выпуска изменился: $($entry.Name)"
        }
    }
    & (Join-Path $settings.Directory 'Launcher.ps1') -Wizard -StateRoot $settings.State -Revision $settings.Revision -GatewayUri $settings.Gateway
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    $null = Read-Host 'Нажмите Enter для выхода'
    exit 1
} finally {
    foreach ($stream in $locks) { $stream.Dispose() }
}
'@
    $command = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($template.Replace('__CONFIGURATION__',$encoded)))
    $executable = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
    try {
        $child = Start-Process -FilePath $executable -ArgumentList @('-NoProfile','-ExecutionPolicy','RemoteSigned','-EncodedCommand',$command) -Verb RunAs -Wait -PassThru
        if ($child.ExitCode) { Write-YtfConsoleLine 'Мастер с повышенными правами завершился с ошибкой.' Yellow }
    } catch {
        Write-YtfConsoleLine 'Не удалось открыть мастер с повышенными правами. Обычный режим остаётся доступным.' Yellow
    }
}

function Invoke-YtfWizardFromMenu {
    try {
        foreach ($module in @('Engine','Catalog','Diagnostics','Reports','Maintenance','Wizard')) {
            . (Join-Path $PSScriptRoot "Setup/$module.ps1")
        }
        $wizardResult = Start-YtfWizard $state $root $platform $Revision $catalog {
            param($apps,$preset,$purpose,$library)
            Select-Apps $apps -Wizard -Preset $preset -Purpose $purpose -LibraryRoot $library
        } -CanElevate:([bool]$ReleaseProof)
        if ($wizardResult -contains 'elevate') { Start-YtfElevatedWizard }
    } catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
}
try {
    Send-Pending
    if ($Wizard) { Invoke-YtfWizardFromMenu }
    while ($true) {
        Write-Host ''
        Write-YtfConsoleLine "YehorTools | Библиотека $root"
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
