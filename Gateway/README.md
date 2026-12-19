# Gateway — v0.1 alpha
Worker: https://yehortools-gateway.ordo-bot.workers.dev/
Владелец развернул только health-check v0.0; configured=true в Preview подтверждает наличие секрета, но не валидность PAT. Новый код не развёрнут.
- GITHUB_TOKEN — существующий PAT (Contents read, Issues write), только в Worker Secret.
- RELEASE_REF — полный SHA отдельно проверенной и одобренной ревизии. Не использовать main автоматически.
- REPORT_LIMITER — обязательный rate-limit binding для выдачи и POST /report. Конфигурация в wrangler.jsonc (namespace_id проверить на уникальность). Лимит 5/мин на IP и общий ключ в каждой локации на маршрут; не строгий глобальный лимит и не аутентификация. Публичный запуск означает возможность поддельных отчётов. При злоупотреблении отключить маршрут. Без D1/KV/R2.
- Разрешены только фиксированные Bootstrap.ps1, Launcher.ps1, Catalog/apps.json из указанного SHA.
- JSON до 16 KiB, строгая схема, без путей, имён, серийников, сырых исключений и токенов. Номер Issue только после HTTP 201.
- Повторная доставка пока at-least-once: UUID позволяет обнаружить дубли; строгой идемпотентности нет. Ревизия отчёта — непроверенное заявление клиента.
- Bootstrap сохраняет файлы, сверяет SHA-256 из того же HTTPS-канала: это проверка целостности, не независимая цифровая подпись. Не обходить Execution Policy. Однострочная команда после приёмки.
- До публикации проверить обе архитектуры Windows, отказ по невалидным/слишком большим данным, отсутствие binding, GitHub read и тестовый Issue.
Документация: https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/ и https://docs.github.com/en/rest/repos/contents

## Alpha 2: контролируемое развёртывание
Rate-limit binding не настраивается в обычном редакторе Dashboard: использовать Wrangler >=4.36.0 с конфигурацией Gateway/wrangler.jsonc. keep_vars=true сохраняет существующие обычные переменные; существующий секрет не заменять. Перед deploy убедиться, что выбран правильный Cloudflare аккаунт/Worker. После deploy добавить RELEASE_REF как Text, указав SHA проверяемого коммита; для лабораторного теста alpha допускается только явное решение владельца. Проверка / должна показать configured=true, releaseReady=true, reportLimiter=true; это ещё не подтверждает GitHub API. Проверить /bundle (GET) и тестовый POST /report. Без limiter рабочие маршруты закрыты.

Повторный отчёт с тем же UUID и содержимым ищется среди 50 последних Issues перед созданием. Это best-effort, не атомарно и не строгая дедупликация. Отчёты с ошибками HTTP 400/413/415 остаются в локальной папке Rejected, остальные могут повторяться. Пакеты устанавливаются только после подтверждения. Для лабораторного запуска скачивать bootstrap на диск, не выполнять через IEX и не отключать Execution Policy.

### Первый лабораторный deploy
Скачать ZIP ревизии 0629b4cc36c166e49ae873b61b86600944c2cfc8 из GitHub, распаковать. В корне выполнить npm.cmd test (Node >=22), затем перейти в Gateway. npx.cmd --yes wrangler@4.102.0 whoami; при необходимости npx.cmd --yes wrangler@4.102.0 login. Убедиться в правильном аккаунте, затем npx.cmd --yes wrangler@4.102.0 deploy --keep-vars. После этого в Dashboard > Settings > Variables and Secrets задать RELEASE_REF (Text) = 0629b4cc36c166e49ae873b61b86600944c2cfc8, сохранив GITHUB_TOKEN. Это лабораторная alpha, не стабильная публикация. Проверить / и /bundle до исполнения скриптов. Secrets не удаляются обычным deploy; https://developers.cloudflare.com/workers/wrangler/commands/workers/. 

## Alpha 3 и D1

Код сохраняет старые маршруты, пока настроена ревизия Alpha 2. Для параллельной проверки Alpha 3 используйте отдельный Free Worker. Пример `wrangler.alpha3.example.jsonc` требует подстановки идентификатора собственной тестовой D1. Существующий рабочий `wrangler.jsonc` не включает D1 и расписание.

- `LEGACY_RELEASE_REF` — доверенный полный SHA Alpha 2; `RELEASE_REF` — доверенный полный SHA Alpha 3. `RELEASE_VERSION=0.1.0-alpha.3` открывает `/bundle-alpha3` и `/version`.
- `GITHUB_TOKEN` — секрет Worker с доступом на чтение файлов. Разрешение на создание Issues необходимо только для экспорта. В клиентском коде токена нет.
- `SETUP_DB` — привязка отдельной D1. Сначала выполните локальную миграцию `wrangler d1 migrations apply yehortools-setup-alpha3 --local --config wrangler.alpha3.example.jsonc`. При лабораторном развёртывании повторите с `--remote` и проверенной конфигурацией.
- `SETUP_REPORTS_ENABLED=1` открывает `POST /setup-report`. Максимум 16 КиБ, фиксированные поля, согласие в запросе и проверка SHA текущего выпуска. Лимиты на IP и общий ключ действуют в каждой точке Cloudflare. Они уменьшают спам, но публичному клиенту не дают аутентификацию.
- `SETUP_EXPORT_ENABLED=1` дополнительно разрешает экспорт максимум одного отчёта за вызов Cron; оставьте `0` до отдельной проверки GitHub. Обработка повторов опирается на ID в D1. Неизвестный результат помечается `review` или остаётся `sending`, если прервалась запись квитанции. Перед ручным разбором найдите Issue по UUID. Автоматического повторного создания Issue нет.
- Cron каждые 15 минут также очищает до 50 записей старше 7 суток за вызов. Очистка D1 не удаляет уже созданные Issues. Для выключения приёма задайте флаг `0`; для очистки сохранённых данных оставьте Cron с привязкой D1 до завершения чистки.

Лабораторный офлайн-запуск использует ZIP приватного репозитория. После публикации доверенной версии её локальный `Bootstrap.ps1` и `Catalog/release-files.json` можно использовать с `-ExpectedRevision <полный-SHA>`. Шлюз не заменяет хеши доверенного манифеста. Прежняя команда Alpha 2 не загружает Alpha 3 через `/bundle`.

Документация от 2026-12-19: [лимиты D1](https://developers.cloudflare.com/d1/platform/limits/), [миграции D1](https://developers.cloudflare.com/d1/reference/migrations/).
