# YehorToolsForWin

Alpha 6 объединяет диагностику Windows, обратимую настройку и каталог программ. Целевая платформа для оптимизаций — Windows 10 22H2 x86 и x64 с Windows PowerShell 5.1. Ветка dev/alpha-6 предназначена для лабораторной приёмки. Версия пакета — 0.1.0-alpha.6.

## Первый запуск

Скачайте ZIP проверенного коммита Alpha 6, распакуйте его и откройте Windows PowerShell в папке проекта.

~~~powershell
.\Bootstrap.ps1 -SelfTest
.\Bootstrap.ps1 -StateRoot 'E:\YehorToolsForWin\Data'
~~~

Укажите другой локальный путь, если диска E нет. Для быстрой диагностики выберите **7**, для индивидуального плана и программ — **6 → Комплексная настройка**. Мастер показывает пресет по диагностике и предлагает редактируемый план. Для настроек используйте стрелки, Tab, пробел и Enter. Условные действия подтверждаются по одному. Программы выбираются вручную.

В меню **5** доступен самостоятельный YehorSetup. Каталог открывается через **1**, отчёты через **4**, история и восстановление через **8**. После прерывания снова откройте **6**. Если есть незавершённая запись отката, сначала восстановите её через **8**.

~~~powershell
.\YehorSetup.ps1 -Mode Plan -Preset Legacy -Purpose Gaming
.\YehorSetup.ps1 -Mode DeepDiagnose -ComponentHealth -UpdateHealth
.\YehorSetup.ps1 -Mode History -StateRoot 'E:\YehorToolsForWin\Data\Setup'
.\YehorSetup.ps1 -Mode Restore -RestoreAll -Approve -StateRoot 'E:\YehorToolsForWin\Data\Setup'
~~~

Для точечного отката передайте `-TransactionId` и `-RuleId`. Откат выполняется в исходной учётной записи с исходной папкой данных. Программы MSI удаляются через Windows, портативные копии — отдельно из библиотеки. Сохраните `Setup\recovery.json`, пока нужен откат.

### Обслуживание

~~~powershell
.\YehorSetup.ps1 -Mode Maintenance -MaintenanceAction Preview -DriveLetter C
.\YehorSetup.ps1 -Mode Maintenance -MaintenanceAction TempList
~~~

План тома учитывает тип и состояние накопителя. Анализ выполняется отдельно, обслуживание требует подтверждения. Предпросмотр пользовательской Temp показывает отдельные старые файлы. Реальные изменения проверяйте на лабораторной копии Windows.

[Состояние](STATUS.md) · [Единая приёмка](TESTING.md) · [Правила пресетов](PRESET-RULES.md) · [Программы и источники](Catalog/SOURCES.md) · [Архитектура](ARCHITECTURE.md) · [Шлюз](Gateway/README.md)
