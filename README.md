# YehorToolsForWin

## Быстрый запуск

**YehorToolsForWin RC2 — одна команда для Windows 10 22H2.**

Откройте обычный Windows PowerShell 5.1 (без администратора), скопируйте весь блок кнопкой копирования и вставьте его в консоль. Git, Wrangler, предварительное скачивание файлов и диск E: не нужны. Подходит для слабых ноутбуков и обычных ПК: мастер предложит пресет после диагностики.

```powershell
& {
    $ErrorActionPreference = 'Stop'
    $rev = '254dd0fa77a0c68f97c0a8a1ab5df1493efff821'
    $url = 'https://yehortools-rc2-delivery.ordo-bot.workers.dev'
    $root = Join-Path $env:LOCALAPPDATA 'YehorToolsForWin\Network'
    $bootHash = '36f4004f4b25b432e26a50b23b820437289ad30997971b94ce2fe8ff305c9b66'
    $manifestHash = '9bd4ab148116f54058c04cc017a0b3415aaef32d7317f7d7a79063b76faf5bbc'

    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $p = Join-Path $root "Bootstrap-$rev.ps1"

    if (-not (Test-Path -LiteralPath $p)) {
        $tls = [Net.ServicePointManager]::SecurityProtocol
        try {
            [Net.ServicePointManager]::SecurityProtocol = $tls -bor [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -UseBasicParsing `
                -Uri "$url/rc2/$rev/bootstrap.ps1" `
                -OutFile "$p.part" `
                -MaximumRedirection 0

            if ((Get-FileHash -LiteralPath "$p.part" -Algorithm SHA256).Hash -ne $bootHash) {
                throw 'Bootstrap SHA-256 mismatch.'
            }

            Move-Item -LiteralPath "$p.part" -Destination $p
        } finally {
            [Net.ServicePointManager]::SecurityProtocol = $tls
            if (Test-Path -LiteralPath "$p.part") {
                Remove-Item -LiteralPath "$p.part" -Force
            }
        }
    }

    if ((Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash -ne $bootHash) {
        throw 'Bootstrap SHA-256 mismatch.'
    }

    Unblock-File -LiteralPath $p

    powershell.exe -NoProfile `
        -ExecutionPolicy RemoteSigned `
        -File $p `
        -ExpectedRevision $rev `
        -ManifestSha256 $manifestHash `
        -GatewayUri $url `
        -Wizard
}
```

**Только самопроверка:** замените последнюю строку `-Wizard` на `-SelfTest`. Настройки Windows и программы при самопроверке не изменяются.

> RC2 — кандидат выпуска, не Stable. Сетевая самопроверка на Windows 10 x64 прошла: 15/15 PowerShell-файлов, 8 приложений, 40 правил. Полное применение, установка, откат, запуск мастера именно этой универсальной командой и x86 ещё требуют практической проверки. Первый полный запуск выполняйте на тестовом ноутбуке. Перед применением мастер показывает план и запрашивает подтверждение.

[Инструкция первого запуска](https://github.com/Ramoomes/YehorToolsForWin/blob/254dd0fa77a0c68f97c0a8a1ab5df1493efff821/FIRST-RUN.md) · [Исходники опубликованной RC2](https://github.com/Ramoomes/YehorToolsForWin/tree/254dd0fa77a0c68f97c0a8a1ab5df1493efff821)

Личный бесплатный инструментарий для Windows. Цель — воспроизводимая установка полезных программ и подготовка уже установленной Windows без постоянной фоновой нагрузки.

## Два направления

- **YehorTools** — каталог полезных утилит, выбор и скачивание через PowerShell, запуск и обновление, понятные описания и примеры.
- **YehorSetup** — подготовка компьютера по пресетам Standard, Lightweight, Legacy или Custom: диагностика, программы, настройки и рекомендации по драйверам без автоматической установки.

Первый релиз и текущая разработка — исключительно Windows 10, обязательно x64 и x86 (32-bit), Windows PowerShell 5.1. Windows 11, 7 и 8.1 — отдельные будущие модули. Общий лаунчер определяет ОС и её архитектуру, показывает выбор модулей и блокирует несовместимые действия. Переустановка Windows исключена из текущего проекта.

Начало новой сессии: [HANDOFF.md](HANDOFF.md).

Документы: [IDEAS](IDEAS.md) · [ROADMAP](ROADMAP.md) · [STATUS](STATUS.md) · [AGENTS](AGENTS.md) · [CHANGELOG](CHANGELOG.md) · [PRESET-RULES](PRESET-RULES.md).

Репозиторий приватный. Не хранить пароли, токены, персональные данные и диагностические отчёты с чужих ПК. Ветка main содержит ранний код Alpha 2; команда выше загружает отдельную опубликованную ревизию RC2, а не код main. Стабильный выпуск ещё не подтверждён. См. [TESTING RC2](https://github.com/Ramoomes/YehorToolsForWin/blob/254dd0fa77a0c68f97c0a8a1ab5df1493efff821/TESTING.md) и [Gateway RC2](https://github.com/Ramoomes/YehorToolsForWin/blob/254dd0fa77a0c68f97c0a8a1ab5df1493efff821/Gateway/README.md).
