# YehorToolsForWin

Alpha 4 объединяет каталог 7-Zip, SumatraPDF и Notepad++ с YehorSetup для диагностики и обратимой оптимизации Windows. Цель — Windows 10 22H2 x64/x86, Windows PowerShell 5.1. Кандидат из ветки `dev/alpha-4` предназначен для лабораторной проверки.

## Первый запуск

Скачайте ZIP ветки через **Code → Download ZIP**, распакуйте на диск с запасом места и откройте Windows PowerShell в папке проекта.

```powershell
.\Bootstrap.ps1 -SelfTest
.\Bootstrap.ps1 -StateRoot 'E:\YehorToolsForWin\Data'
```

Пункт **5** открывает YehorSetup. Начните с диагностики и предпросмотра. Стрелки и PgUp/PgDn перемещают по списку, пробел отмечает действие, Enter показывает план, Esc отменяет выбор. Условные действия выбираются вручную, часть требует прав администратора и распространяется на весь ПК.

```powershell
.\YehorSetup.ps1 -Mode Plan -Preset Legacy -Purpose Gaming
.\YehorSetup.ps1 -Mode DeepDiagnose
.\YehorSetup.ps1 -Mode History -StateRoot 'E:\YehorToolsForWin\Data\Setup'
.\Restore-YehorSetup.ps1 -StateRoot 'E:\YehorToolsForWin\Data\Setup' -Approve
```

Восстановление по умолчанию берёт последнюю активную операцию. Для точечного отката укажите `-TransactionId` и `-RuleId` из истории. Восстанавливайте под той же учётной записью и из той же папки данных. При конфликте со свежим изменением откат блокируется.

Офлайн-запуск сверяет файлы по манифесту. Каталог использует сеть для скачивания установщиков. Для удаления сначала откатите нужные операции, затем удалите папку программы. Папку данных сохраняйте, пока нужны восстановление и отчёты.

[Каталог и границы](PRESET-RULES.md) · [Единая приёмка](TESTING.md) · [Состояние](STATUS.md) · [Шлюз](Gateway/README.md).
