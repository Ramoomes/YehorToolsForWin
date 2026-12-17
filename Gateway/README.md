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
