#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^[a-f0-9]{40}$')][string]$Revision = ('0' * 40),
    [switch]$SelfTest,
    [string]$StateRoot,
    [uri]$GatewayUri = 'https://yehortools-gateway.ordo-bot.workers.dev'
)
$ErrorActionPreference = 'Stop'
$version = '0.1.0-alpha.5'
if (-not $GatewayUri.IsAbsoluteUri -or $GatewayUri.Scheme -ne 'https' -or -not $GatewayUri.Host -or
    $GatewayUri.AbsolutePath -ne '/' -or $GatewayUri.UserInfo -or $GatewayUri.Query -or $GatewayUri.Fragment) {
    throw 'Адрес шлюза должен быть HTTPS-адресом без пути, параметров и учётных данных.'
}
$gateway = $GatewayUri.GetLeftPart([UriPartial]::Authority)
$catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Catalog\apps.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$catalog = @($catalog)
if ($SelfTest) {
    foreach ($p in $catalog) {
        foreach ($a in @('x86','x64')) {
            if ($p.variants.$a.sha256 -notmatch '^[a-f0-9]{64}$') { throw 'Invalid hash' }
            if (([uri]$p.variants.$a.url).Scheme -ne 'https') { throw 'Invalid URL' }
        }
    }
    Write-Output 'Catalog OK (no installation)'
    return
}
. (Join-Path $PSScriptRoot 'Setup/Platform.ps1')
$platform = Get-YtfPlatform
$build = $platform.Build
$arch = $platform.Architecture
if (-not $platform.Supported) {
    Write-Host 'Целевая система — Windows 10 x86/x64.' -ForegroundColor Yellow
    return
}
if (-not $StateRoot) { $StateRoot = Join-Path $env:LOCALAPPDATA 'YehorToolsForWin' }
$state = [IO.Path]::GetFullPath($StateRoot)
$pending = Join-Path $state 'Pending'
$root = Join-Path $state 'Library'
$results = New-Object 'System.Collections.Generic.List[object]'
$reportEnabled = $false
Write-Host "YehorToolsForWin $version | Windows 10 $arch (build $build)"
if ($Revision -ne ('0' * 40)) {
    Write-Host 'При согласии в закрытый GitHub отправятся новые и ожидающие отчёты каталога.'
    Write-Host 'В отчёте версия, сборка, разрядность, операции и коды ошибок.'
    $reportEnabled = (Read-Host 'Введите 1 для согласия. Enter — только локальные отчёты') -eq '1'
}
New-Item -ItemType Directory -Path $pending -Force | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
function Add-Result($App,$Action,$Status,$Code) {
    $results.Add([pscustomobject]@{ app=$App; action=$Action; status=$Status; code=$Code })
}
function Find-App($App) {
    $folder = Join-Path $root $App.id
    if (Test-Path -LiteralPath $folder -PathType Container) {
        $matches = @(Get-ChildItem -LiteralPath $folder -Filter $App.exe -File -ErrorAction SilentlyContinue)
        if ($matches.Count -eq 1) { return $matches[0].FullName }
    }
    if ($App.id -eq '7zip') {
        foreach ($base in @($env:ProgramW6432,$env:ProgramFiles,[Environment]::GetEnvironmentVariable('ProgramFiles(x86)'))) {
            if ($base) {
                $file = Join-Path $base '7-Zip\7zFM.exe'
                if (Test-Path -LiteralPath $file -PathType Leaf) { return $file }
            }
        }
    }
    return $null
}
function Select-Apps($Apps) {
    if ($Apps.Count -eq 0) { return }
    $chosen = @{}
    for ($i=0; $i -lt $Apps.Count; $i++) { $chosen[$i] = ($Apps[$i].group -eq 'basic' -and -not (Find-App $Apps[$i])) }
    $pos = 0
    try {
        while ($true) {
            Clear-Host
            Write-Host 'YEHORTOOLS — выбор программ'
            for ($i=0; $i -lt $Apps.Count; $i++) {
                $mark = if (Find-App $Apps[$i]) { '=' } elseif ($chosen[$i]) { 'x' } else { ' ' }
                $cursor = if ($i -eq $pos) { '>' } else { ' ' }
                Write-Host "$cursor [$mark] $($Apps[$i].name) $($Apps[$i].version) — $($Apps[$i].description)"
            }
            Write-Host 'Стрелки ↑/↓ — выбор | Пробел — отметить/снять | Enter — готово | Esc — назад'
            $key = [Console]::ReadKey($true).Key
            switch ($key) {
                UpArrow { $pos = ($pos + $Apps.Count - 1) % $Apps.Count }
                DownArrow { $pos = ($pos + 1) % $Apps.Count }
                Spacebar { if (-not (Find-App $Apps[$pos])) { $chosen[$pos] = -not $chosen[$pos] } }
                Enter { for ($i=0; $i -lt $Apps.Count; $i++) { if ($chosen[$i]) { $Apps[$i] } }; return }
                Escape { return }
            }
        }
    } catch {
        Write-Host 'Клавиатурное меню недоступно. Введите номера через запятую.'
        for ($i=0; $i -lt $Apps.Count; $i++) { Write-Host "$($i+1). $($Apps[$i].name)" }
        $nums = @((Read-Host 'Номера или Enter для отмены') -split ',' | ForEach-Object { $_.Trim() })
        for ($i=0; $i -lt $Apps.Count; $i++) { if ($nums -contains [string]($i+1)) { $Apps[$i] } }
    }
}
function Install-App($App) {
    $folder = Join-Path $root $App.id
    $tmp = $null
    $staging = $null
    $stage = 'download'
    try {
        if (Find-App $App) { Add-Result $App.id 'install' 'skipped' 'already-present'; return }
        if (Test-Path -LiteralPath $folder) { Add-Result $App.id 'install' 'skipped' 'folder-exists'; return }
        $variant = $App.variants.$arch
        $tmp = Join-Path $env:TEMP ('YTF-' + [guid]::NewGuid().ToString('N') + '.' + $App.kind)
        Write-Host "Загрузка $($App.name)..."
        Invoke-WebRequest -Uri $variant.url -UseBasicParsing -OutFile $tmp -TimeoutSec 180
        $stage = 'hash'
        if ((Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash -ne $variant.sha256) { throw 'Hash mismatch' }
        $stage = 'install'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        if ($App.kind -eq 'zip') {
            $staging = Join-Path $root ('.ytf-' + [guid]::NewGuid().ToString('N'))
            Expand-Archive -LiteralPath $tmp -DestinationPath $staging -ErrorAction Stop
            $matches = @(Get-ChildItem -LiteralPath $staging -Filter $App.exe -File)
            if ($matches.Count -ne 1) { throw 'Unexpected archive layout' }
            if (Test-Path -LiteralPath $folder) { throw 'Destination already exists' }
            [IO.Directory]::Move($staging,$folder)
        } elseif ($App.kind -eq 'msi') {
            $installerArgs = '/i "' + $tmp + '" /passive /norestart INSTALLDIR="' + $folder + '"'
            $p = Start-Process -FilePath msiexec.exe -ArgumentList $installerArgs -Wait -PassThru
            if ($p.ExitCode -notin 0,3010) { Add-Result $App.id 'install' 'error' ('msi-' + $p.ExitCode); return }
            if ($p.ExitCode -eq 3010) { Write-Host 'Установщик рекомендует перезагрузку.' }
        } else { throw 'Unknown installer type' }
        $stage = 'verify'
        if (-not (Find-App $App)) { throw 'Executable not found' }
        Add-Result $App.id 'install' 'ok' 'verified-path'
    } catch {
        Write-Host "Ошибка: $($App.name), этап $stage. Продолжаем независимые операции." -ForegroundColor Yellow
        Add-Result $App.id 'install' 'error' ($stage + '-failed')
    } finally {
        if ($staging -and (Test-Path -LiteralPath $staging)) { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue }
        if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}
function Send-Pending {
    if (-not $reportEnabled -or $Revision -eq ('0' * 40)) { return }
    foreach ($file in @(Get-ChildItem -LiteralPath $pending -Filter '*.json' -File | Sort-Object LastWriteTime | Select-Object -First 3)) {
        try {
            if ($file.Length -gt 16384) { continue }
            $body = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
            $answer = Invoke-RestMethod -Uri "$gateway/report" -Method Post -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 15
            if ($answer.accepted -eq $true -and [int]$answer.issue -gt 0) { Remove-Item -LiteralPath $file.FullName -Force; Write-Host "Отчёт отправлен: #$($answer.issue)" } else { throw 'Missing delivery receipt' }
        } catch {
            $httpCode = 0
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) { $httpCode = [int]$_.Exception.Response.StatusCode }
            if ($httpCode -in 400,413,415) {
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
try {
    Send-Pending
    while ($true) {
        Write-Host ''
        Write-Host "YEHORTOOLS | $root"
        Write-Host '[1] Выбрать программы  [2] Запустить программу  [3] Папка библиотеки'
        Write-Host '[4] Последний отчёт  [5] YehorSetup  [0] Выход'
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
            '4' { $last = Join-Path $state 'LastReport.json'; if (Test-Path -LiteralPath $last) { Get-Content -LiteralPath $last -Encoding UTF8 } else { Write-Host 'Отчёта пока нет.' } }
            '5' {
                try { & (Join-Path $PSScriptRoot 'YehorSetup.ps1') -StateRoot (Join-Path $state 'Setup') -Revision $Revision -GatewayUri $GatewayUri }
                catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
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
