# YehorToolsForWin

Alpha 5 объединяет YehorSetup и каталог утилит. Целевая система — Windows 10 22H2 x64/x86 и Windows PowerShell 5.1. Ветка `dev/alpha-5` предназначена для лабораторной приёмки.

## Первый запуск

Скачайте ZIP ветки, распакуйте на диск с запасом места и откройте Windows PowerShell в папке проекта.

~~~powershell
.\Bootstrap.ps1 -SelfTest
.\Bootstrap.ps1 -StateRoot 'E:\YehorToolsForWin\Data'
~~~

В меню выберите **5 → YehorSetup**. Диагностика и план читают систему без применения. Стрелки и PgUp/PgDn перемещают список, Tab меняет фильтр, пробел выбирает действие, Enter показывает полный план. Для условных действий требуется отдельное подтверждение.

~~~powershell
.\YehorSetup.ps1 -Mode Plan -Preset Legacy -Purpose Gaming
.\YehorSetup.ps1 -Mode DeepDiagnose
.\YehorSetup.ps1 -Mode History -StateRoot 'E:\YehorToolsForWin\Data\Setup'
.\YehorSetup.ps1 -Mode Restore -RestoreAll -Approve -StateRoot 'E:\YehorToolsForWin\Data\Setup'
~~~

Точечный откат принимает `-TransactionId` и `-RuleId`. Используйте исходную учётную запись и папку данных. Перед удалением программы сначала откатите выбранные операции. Отчёты и журнал храните, пока нужен откат.

### Отдельное обслуживание

~~~powershell
.\YehorSetup.ps1 -Mode Maintenance -MaintenanceAction Preview -DriveLetter C
.\YehorSetup.ps1 -Mode Maintenance -MaintenanceAction TempList
~~~

План тома показывает применимость штатного Defrag или ReTrim. Команды обслуживания и переработки одного старого `.tmp` не участвуют в откате. Образцы для тестового стенда находятся в инструкции приёмки.

[Возможности и ограничения](PRESET-RULES.md) · [Единая приёмка](TESTING.md) · [Состояние](STATUS.md) · [Шлюз](Gateway/README.md).
