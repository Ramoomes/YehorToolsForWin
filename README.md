# YehorToolsForWin

Личный бесплатный инструментарий для Windows. Цель — воспроизводимая установка полезных программ и подготовка уже установленной Windows без постоянной фоновой нагрузки.

## Два направления

- **YehorTools** — каталог полезных утилит, выбор и скачивание через PowerShell, запуск и обновление, понятные описания и примеры.
- **YehorSetup** — подготовка компьютера по пресетам Standard, Lightweight, Legacy или Custom: диагностика, программы, настройки и рекомендации по драйверам без автоматической установки.

Первый релиз и текущая разработка — исключительно Windows 10, обязательно x64 и x86 (32-bit), Windows PowerShell 5.1. Windows 11, 7 и 8.1 — отдельные будущие модули. Общий лаунчер определяет ОС и её архитектуру, показывает выбор модулей и блокирует несовместимые действия. Переустановка Windows исключена из текущего проекта.

Начало новой сессии: [HANDOFF.md](HANDOFF.md).

Документы: [IDEAS](IDEAS.md) · [ROADMAP](ROADMAP.md) · [STATUS](STATUS.md) · [AGENTS](AGENTS.md) · [CHANGELOG](CHANGELOG.md) · [PRESET-RULES](PRESET-RULES.md).

Репозиторий приватный. Не хранить пароли, токены, персональные данные и диагностические отчёты с чужих ПК. Первый код v0.1 alpha.2 добавлен; проверенного релиза нет. См. [TESTING.md](TESTING.md) и [Gateway/README.md](Gateway/README.md).
## Запуск Alpha 2

В Windows PowerShell 5.1 вставьте команду целиком. Перед меню программа покажет уведомление об отправке отчётов. Введите `0`, чтобы отключить отправку на этот запуск.

```powershell
& { param([switch]$SelfTest) $ErrorActionPreference = 'Stop'; $tls = [Net.ServicePointManager]::SecurityProtocol; $p = Join-Path $env:TEMP ('YTF-' + [guid]::NewGuid().ToString('N') + '.ps1'); try { [Net.ServicePointManager]::SecurityProtocol = $tls -bor [Net.SecurityProtocolType]::Tls12; $r = Invoke-WebRequest -UseBasicParsing -Uri 'https://yehortools-gateway.ordo-bot.workers.dev/bootstrap.ps1' -TimeoutSec 30 -MaximumRedirection 0; $sha = [string]$r.Headers['X-YTF-SHA256']; if ($sha -notmatch '^[a-f0-9]{64}$') { throw 'Missing bootstrap SHA-256' }; [IO.File]::WriteAllBytes($p, $r.RawContentStream.ToArray()); if ((Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash -ne $sha) { throw 'Bootstrap SHA-256 mismatch' }; & $p -SelfTest:$SelfTest } finally { [Net.ServicePointManager]::SecurityProtocol = $tls; Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue } }
```

Для самопроверки каталога добавьте ` -SelfTest` после последней закрывающей фигурной скобки. Самопроверка скачивает Bootstrap, Launcher и каталог, сверяет SHA-256 и завершается до меню, установки и отправки отчётов.

Команда получает скрипты и контрольные суммы с одного HTTPS-шлюза. SHA-256 подтверждает целостность передачи. Доверие к коду зависит от шлюза и опубликованной ревизии. Действующая политика выполнения PowerShell применяется при запуске обоих скриптов.
