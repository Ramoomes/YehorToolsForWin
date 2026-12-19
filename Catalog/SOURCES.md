# Каталог программ Alpha 6

Пакеты берутся из каналов издателей. Хеши и размеры в байтах закреплены в `apps.json`. Для MSI нужны права администратора. Портативные пакеты распаковываются в библиотеку. Приёмка на Windows описана в `TESTING.md`.

| Программа | Версия | МиБ x86 / x64 | Лицензия и источник |
|---|---|---:|---|
| 7-Zip | 26.06 | 1,50 / 1,91 | LGPL/BSD с ограничениями unRAR. [Релиз и хеши](https://github.com/ip7z/7zip/releases/tag/26.06) · [Параметр INSTALLDIR](https://github.com/microsoft/winget-pkgs/blob/master/manifests/7/7zip/7zip/26.06/7zip.7zip.installer.yaml) |
| SumatraPDF | 3.6.1 | 8,94 / 9,57 | GPL-3.0/BSD-2-Clause. Хеши скачанных ZIP совпали с закреплёнными. [Издатель](https://www.sumatrapdfreader.org/download-free-pdf-viewer) |
| Notepad++ | 8.9.9.1 | 7,57 / 7,98 | GPL-3.0. [Релиз, размеры и хеши](https://github.com/notepad-plus-plus/notepad-plus-plus/releases/tag/v8.9.9.1) |
| Firefox ESR en-US | 153.9.0esr | 76,07 / 86,13 | MPL-2.0. [SHA256SUMS](https://archive.mozilla.org/pub/firefox/releases/153.9.0esr/SHA256SUMS) · [MSI](https://support.mozilla.org/en-US/kb/deploy-firefox-msi-installers) |
| LibreOffice | 26.8.3 | 337,86 / 358,88 | MPL-2.0 и LGPL-3.0 или новее. Win32 помечен издателем как устаревающий. [Требования](https://www.libreoffice.org/get-help/system-requirements/) · [x86 хеш и размер](https://download.documentfoundation.org/libreoffice/stable/26.8.3/win/x86/LibreOffice_26.8.3_Win_x86.msi.mirrorlist) · [x64](https://download.documentfoundation.org/libreoffice/stable/26.8.3/win/x86_64/LibreOffice_26.8.3_Win_x86-64.msi.mirrorlist) |
| VLC | 3.0.24 | 77,60 / 78,93 | GPL-2.0/LGPL-2.1 или новее. Проверены хеши скачанных ZIP и вложенный путь VLC. [Релиз VideoLAN](https://download.videolan.org/pub/videolan/vlc/3.0.24/) |
| WinDirStat | 2.9.3 | 3,61 / 3,61 | GPL-3.0 или новее. Общий ZIP содержит отдельные x86 и x64. [Издатель](https://windirstat.net/download) |
| Sysinternals Coreinfo | 4.02 | 3,03 / 3,03 | Условия Sysinternals. Проверены ZIP Microsoft и раздельные исполняемые файлы GUI. Если Microsoft заменит архив по постоянному URL, установка остановится на контрольной сумме. [Издатель](https://learn.microsoft.com/en-us/sysinternals/downloads/coreinfo) |

Quick Assist устанавливается пользователем через Microsoft Store и не учитывается как пакет. Доступность магазина зависит от системы и политики организации. [Документация Microsoft](https://support.microsoft.com/en-gb/windows/apps/solve-pc-problems-remotely-using-quick-assist)

Для портативной программы учитывается точный путь в библиотеке. Для уже установленной программы проверяются известные пути в Program Files и локальном профиле. Произвольные пользовательские папки и нестандартные MSI-пути могут потребовать ручной проверки. Для одной категории мастер принимает один пакет за сеанс.
