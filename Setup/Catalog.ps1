function Get-YtfRules {
    $common = @{
        MinBuild = 19045
        MaxBuild = 19045
        Architectures = @('x86', 'x64')
        Provider = 'UserRegistry'
        Category = 'Интерфейс'
        TargetPresent = $true
        Risk = 'low'
        Access = 'CurrentUser'
        Dependencies = 'Профиль пользователя Windows и существующий раздел реестра'
        Verification = 'Прочитать тип и значение после записи, проверить эффект после повторного входа'
        Recovery = 'Восстановить исходный тип и значение либо удалить созданный параметр'
        Target = 0
    }
    $rules = @(
        @{
            Id = 'transparency'
            Name = 'Отключить прозрачность интерфейса'
            Key = 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
            ValueName = 'EnableTransparency'
            Kind = 'DWord'
            Profiles = @('Lightweight', 'Legacy')
            Benefit = 'Уменьшает объём эффектов композитинга в элементах оболочки'
            Caveat = 'Меню и панель задач теряют эффект прозрачности. Существенный прирост не подтверждён.'
        }
        @{
            Id = 'window-animation'
            Name = 'Убрать анимацию сворачивания окон'
            Key = 'Control Panel\Desktop\WindowMetrics'
            ValueName = 'MinAnimate'
            Kind = 'String'
            Target = '0'
            Profiles = @('Legacy')
            Benefit = 'Убирает задержку визуального перехода при сворачивании и разворачивании'
            Caveat = 'Переходы становятся мгновенными. Скорость приложений от этого не меняется.'
        }
        @{
            Id = 'taskbar-animation'
            Name = 'Убрать анимацию панели задач'
            Key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
            ValueName = 'TaskbarAnimations'
            Kind = 'DWord'
            Profiles = @('Legacy')
            Benefit = 'Уменьшает количество переходов, которые рисует оболочка'
            Caveat = 'Часть эффектов панели задач пропадёт. Прирост FPS не предполагается.'
        }
        @{
            Id = 'game-background-recording'
            Name = 'Отключить фоновую запись игрового видео'
            Key = 'System\GameConfigStore'
            ValueName = 'GameDVR_Enabled'
            Kind = 'DWord'
            Profiles = @()
            Category = 'Игры'
            Purposes = @('Gaming')
            RequiresPresent = $true
            Risk = 'conditional'
            Benefit = 'Когда запись включена, устраняет работу захвата и записи игрового видео'
            Caveat = 'Фоновый захват и сохранение прошлых игровых моментов станут недоступны.'
        }
    )

    $browserPolicies = @(
        @{ Id = 'edge-startup-boost'; Application = 'Edge'; ValueName = 'StartupBoostEnabled'; MinVersion = 88; Name = 'Edge: отключить предварительный запуск'; Benefit = 'Убирает запуск процессов Edge при входе в Windows'; Caveat = 'Первое открытие Edge может занять дольше.' }
        @{ Id = 'edge-background'; Application = 'Edge'; ValueName = 'BackgroundModeEnabled'; MinVersion = 77; Name = 'Edge: отключить фоновый режим'; Benefit = 'Останавливает поддержку фонового режима браузера после закрытия окон'; Caveat = 'Фоновые уведомления и расширения могут перестать работать после закрытия браузера.' }
        @{ Id = 'chrome-background'; Application = 'Chrome'; ValueName = 'BackgroundModeEnabled'; MinVersion = 19; Name = 'Chrome: отключить фоновый режим'; Benefit = 'Останавливает поддержку фонового режима браузера после закрытия окон'; Caveat = 'Фоновые уведомления и расширения могут перестать работать после закрытия браузера.' }
        @{ Id = 'edge-sleeping-tabs'; Application = 'Edge'; ValueName = 'SleepingTabsEnabled'; MinVersion = 88; Target = 1; Name = 'Edge: включить спящие вкладки'; Benefit = 'Снижает нагрузку от неактивных вкладок'; Caveat = 'Настройка браузера будет управляться политикой. Звук и видео учитываются браузером.' }
        @{ Id = 'edge-sleeping-tabs-5m'; Application = 'Edge'; ValueName = 'SleepingTabsTimeout'; MinVersion = 88; Target = 300; AllowedValues = @(300); RequiredPolicy = 'SleepingTabsEnabled'; Name = 'Edge: усыплять вкладки через 5 минут'; Benefit = 'Раньше освобождает ресурсы без закрытия браузера'; Caveat = 'Требует уже включённой политики спящих вкладок. Пауза может мешать сайтам с длительной фоновой работой.' }
        @{ Id = 'edge-energy-saver'; Introduced = 'Alpha6'; Application = 'Edge'; ValueName = 'BatterySaverModeAvailability'; MinVersion = 160; Target = 1; RequireBattery = $true; Name = 'Edge: экономия энергии при низком заряде'; Benefit = 'Сокращает работу фоновых вкладок, когда аккумулятор разряжается'; Caveat = 'Анимация или видео могут быть менее плавными при низком заряде.' }
        @{ Id = 'chrome-memory-saver'; Application = 'Chrome'; ValueName = 'HighEfficiencyModeEnabled'; MinVersion = 108; Target = 1; Name = 'Chrome: включить экономию памяти'; Benefit = 'Chrome освобождает память неактивных вкладок'; Caveat = 'Отброшенные вкладки могут загружаться заново при возвращении.' }
    )
    foreach ($policy in $browserPolicies) {
        $policy.Provider = 'MachineRegistry'
        $policy.Category = 'Браузеры'
        $policy.Access = 'Administrator'
        $policy.Risk = 'conditional'
        $policy.Kind = 'DWord'
        $policy.Key = if ($policy.Application -eq 'Edge') { 'SOFTWARE\Policies\Microsoft\Edge' } else { 'SOFTWARE\Policies\Google\Chrome' }
        $policy.Profiles = @()
        $policy.Purposes = @('General', 'Media', 'Gaming', 'Office')
        $policy.Dependencies = 'Установленный браузер и локальный ПК без действующей политики'
        $policy.Verification = 'Проверить значение реестра, страницу политик браузера и процессы после закрытия окон'
        $rules += $policy
    }
    $rules += @{
        Id = 'delivery-no-peers'; Name = 'Обновления: скачивать без обмена с другими ПК'
        Category = 'Обновления'; Provider = 'MachineRegistry'; Access = 'Administrator'; Risk = 'conditional'
        Key = 'SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'; ValueName = 'DODownloadMode'; Kind = 'DWord'
        Target = 0; Profiles = @(); Purposes = @('General', 'Media', 'Office', 'Gaming')
        Dependencies = 'Локальный ПК без действующей политики Delivery Optimization'
        Verification = 'Проверить режим Delivery Optimization после обновления политик Windows'
        Benefit = 'Исключает фоновую раздачу обновлений другим компьютерам'
        Caveat = 'Обновления продолжают загружаться по HTTP. Локальная сеть может потерять экономию трафика на нескольких ПК.'
    }
    $rules += @{
        Id = 'delivery-background-cap'; Name = 'Обновления: ограничить фоновую загрузку до 30%'
        Category = 'Обновления'; Provider = 'MachineRegistry'; Access = 'Administrator'; Risk = 'conditional'
        Key = 'SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'; ValueName = 'DOPercentageMaxBackgroundBandwidth'
        Kind = 'DWord'; AllowedValues = @(30); Target = 30; PolicyFile = 'DeliveryOptimization.admx'
        PolicyName = 'PercentageMaxBackgroundBandwidth'; MdmArea = 'DeliveryOptimization'; MdmValue = 'DOPercentageMaxBackgroundBandwidth'
        Editions = @('Professional','ProfessionalN','Enterprise','EnterpriseN','EnterpriseS','Education','EducationN','IoTEnterprise','IoTEnterpriseS')
        Profiles = @(); Purposes = @('General','Media','Office','Gaming')
        Benefit = 'Освобождает часть полосы при фоновой загрузке обновлений'; Caveat = 'Загрузка может длиться дольше; передача от LAN-пиров не ограничивается.'
        Dependencies = 'Редакция Pro/Enterprise/Education/IoT, локальная ADMX и отсутствие более приоритетной политики'
        Verification = 'Сверить процент фоновой загрузки в Delivery Optimization'
    }
    $rules += @{
        Id = 'windows-tips'; Name = 'Windows: убрать системные советы'
        Category = 'Рекомендации Windows'; Provider = 'MachineRegistry'; Access = 'Administrator'; Risk = 'conditional'
        Key = 'SOFTWARE\Policies\Microsoft\Windows\CloudContent'; ValueName = 'DisableSoftLanding'; Kind = 'DWord'
        Target = 1; PolicyFile = 'CloudContent.admx'; PolicyName = 'DisableSoftLanding'; MdmArea = 'Experience'; MdmValue = 'AllowWindowsTips'
        Editions = @('Enterprise','EnterpriseN','EnterpriseS','Education','EducationN','IoTEnterprise','IoTEnterpriseS')
        Profiles = @(); Purposes = @('General','Media','Office','Gaming')
        Benefit = 'Убирает подсказки о возможностях Windows'; Caveat = 'Новые пользователи не будут видеть эти системные советы.'
        Dependencies = 'Поддерживаемая редакция и локальная политика'
        Verification = 'Сверить политику и появление подсказок после повторного входа'
    }
    $rules += @{
        Id = 'store-news-weather-background'; Name = 'Ограничить фон приложений «Новости» и «Погода»'
        Category = 'Фоновые приложения'; Provider = 'MachineRegistry'; Access = 'Administrator'; Risk = 'conditional'
        Key = 'SOFTWARE\Policies\Microsoft\Windows\AppPrivacy'; ValueName = 'LetAppsRunInBackground_ForceDenyTheseApps'
        Kind = 'MultiString'; Target = @('Microsoft.BingNews_8wekyb3d8bbwe','Microsoft.BingWeather_8wekyb3d8bbwe')
        PolicyFile = 'AppPrivacy.admx'; PolicyName = 'LetAppsRunInBackground'
        MdmArea = 'Privacy'; MdmValue = 'LetAppsRunInBackground_ForceDenyTheseApps'
        Editions = @('Professional','ProfessionalN','Enterprise','EnterpriseN','EnterpriseS','Education','EducationN','IoTEnterprise','IoTEnterpriseS')
        Profiles = @(); Purposes = @('General','Media','Office','Gaming')
        Benefit = 'Запрещает фоновую работу только этих двух пакетов'; Caveat = 'Живые данные, уведомления и плитки этих приложений могут перестать обновляться.'
        Dependencies = 'Оба штатных пакета, поддерживаемая редакция и проверенная локальная ADMX'
        Verification = 'Сверить ограничение этих двух Package Family Name'
    }
    $rules += @{
        Id = 'defender-scheduled-low-priority'; Name = 'Defender: низкий приоритет плановой проверки'
        Category = 'Обслуживание'; Provider = 'Defender'; Access = 'Administrator'; Risk = 'conditional'
        Kind = 'DefenderPriority'; Target = 1; StartingValue = 0; Profiles = @(); Purposes = @('General','Media','Office','Gaming')
        Benefit = 'Уменьшает конкуренцию плановой проверки за CPU'; Caveat = 'Плановая проверка может завершаться позже.'
        Dependencies = 'Активный Microsoft Defender, доступный штатный командлет и отсутствие политики'
        Verification = 'Перечитать EnableLowCpuPriority, сохраняя расписание и режим защиты'
        Recovery = 'Восстановить исходный приоритет через Set-MpPreference'
    }
    $rules += @{
        Id = 'ui-client-animation'; Name = 'Отключить анимацию внутри окон'; Category = 'Интерфейс'
        Provider = 'Visual'; Kind = 'VisualFlag'; Query = 0x1042; Set = 0x1043
        Profiles = @('Legacy'); Benefit = 'Убирает переходы у приложений, которые учитывают настройку Windows'
        Caveat = 'Интерфейс реагирует без части анимаций. Шрифты, контраст и читаемость сохраняются.'
        Verification = 'Перечитать клиентскую анимацию через SystemParametersInfo'
    }
    $rules += @{
        Id = 'ui-tooltip-animation'; Name = 'Отключить анимацию всплывающих подсказок'; Category = 'Интерфейс'
        Provider = 'Visual'; Kind = 'VisualFlag'; Query = 0x1016; Set = 0x1017
        Profiles = @('Lightweight','Legacy'); Benefit = 'Убирает эффект появления подсказок, которые использует Win32'
        Caveat = 'Сами подсказки остаются доступны.'
        Verification = 'Перечитать значение SPI_GETTOOLTIPANIMATION'
    }
    foreach ($effect in @(
        @{ Id = 'ui-menu-animation'; Name = 'Убрать анимацию меню Win32'; Query = 0x1002; Set = 0x1003; Benefit = 'Убирает задержку анимации при открытии меню'; Profiles = @('Lightweight','Legacy') }
        @{ Id = 'ui-combo-animation'; Name = 'Убрать анимацию раскрывающихся списков'; Query = 0x1004; Set = 0x1005; Benefit = 'Убирает эффект раскрытия списков Win32'; Profiles = @('Legacy') }
        @{ Id = 'ui-list-smooth-scroll'; Name = 'Убрать плавный переход в списках Win32'; Query = 0x1006; Set = 0x1007; Benefit = 'Показывает новую позицию списка сразу'; Profiles = @('Legacy') }
    )) {
        $effect.Introduced = 'Alpha6'
        $effect.Provider = 'Visual'
        $effect.Kind = 'VisualFlag'
        $effect.Dependencies = 'Интерактивный сеанс Windows и штатная функция SystemParametersInfo'
        $effect.Caveat = 'Меняется только визуальный переход в приложениях, которые учитывают параметр Windows.'
        $effect.Verification = 'Перечитать исходное значение через SystemParametersInfo'
        $effect.Recovery = 'Вернуть сохранённое значение через SystemParametersInfo'
        $rules += $effect
    }
    $rules += @{
        Id = 'windows-consumer-experiences'; Introduced = 'Alpha6'; Name = 'Windows: отключить предложения потребительских приложений'
        Category = 'Рекомендации Windows'; Provider = 'MachineRegistry'; Access = 'Administrator'; Risk = 'conditional'
        Key = 'SOFTWARE\Policies\Microsoft\Windows\CloudContent'; ValueName = 'DisableWindowsConsumerFeatures'; Kind = 'DWord'
        Target = 1; PolicyFile = 'CloudContent.admx'; PolicyName = 'DisableWindowsConsumerFeatures'
        MdmArea = 'Experience'; MdmValue = 'AllowWindowsConsumerFeatures'
        Editions = @('Enterprise','EnterpriseN','EnterpriseS','Education','EducationN','IoTEnterprise','IoTEnterpriseS')
        Profiles = @(); Benefit = 'Ограничивает предлагаемые потребительские приложения в новых профилях'
        Caveat = 'Штатные рекомендации исчезнут. Установленные приложения остаются на месте.'
        Dependencies = 'Поддерживаемая редакция Windows, локальная ADMX и отсутствие действующей политики'
        Verification = 'Сверить флаг политики и поведение нового лабораторного профиля'
    }
    $startupApps = @(
        @{ Id = 'startup-steam'; Name = 'Steam: убрать запуск при входе'; Application = 'Steam'; ValueName = 'Steam'; FileName = 'steam.exe'; Arguments = '-silent'; Publisher = 'Valve( Corp(oration)?\.?)?'; Purposes = @('General', 'Media', 'Office', 'Gaming') }
        @{ Id = 'startup-spotify'; Name = 'Spotify: убрать запуск при входе'; Application = 'Spotify'; ValueName = 'Spotify'; FileName = 'Spotify.exe'; Arguments = '(?:--autostart(?: --minimized)?|--minimized)'; Publisher = 'Spotify( AB)?'; Purposes = @('General', 'Media', 'Office', 'Gaming') }
        @{ Id = 'startup-discord'; Name = 'Discord: убрать запуск при входе'; Application = 'Discord'; ValueName = 'Discord'; FileName = 'Discord.exe'; Arguments = '(?:--start-minimized)?'; Publisher = 'Discord Inc\.?'; Uses = @('Gaming','General') }
        @{ Id = 'startup-teams-classic'; Name = 'Teams Classic: убрать прямой запуск при входе'; Application = 'Teams'; ValueName = 'Teams'; FileName = 'Teams.exe'; Arguments = '(?:--system-initiated)?'; Publisher = 'Microsoft Corporation'; Uses = @('Office') }
        @{ Id = 'startup-onedrive'; Name = 'OneDrive: убрать запуск синхронизации при входе'; Application = 'OneDrive'; ValueName = 'OneDrive'; FileName = 'OneDrive.exe'; Arguments = '/background'; Publisher = 'Microsoft Corporation'; Uses = @('Office','General') }
        @{ Id = 'startup-epic'; Name = 'Epic Games Launcher: убрать запуск при входе'; Application = 'Epic'; ValueName = 'EpicGamesLauncher'; FileName = 'EpicGamesLauncher.exe'; Arguments = '-silent'; Publisher = 'Epic Games,? Inc\.?'; Uses = @('Gaming') }
        @{ Id = 'startup-gog'; Name = 'GOG Galaxy: убрать запуск при входе'; Application = 'GOG'; ValueName = 'GalaxyClient'; FileName = 'GalaxyClient.exe'; Arguments = '/launchViaAutoStart'; Publisher = 'GOG sp\. z o\.o\.'; Uses = @('Gaming') }
    )
    foreach ($app in $startupApps) {
        $app.Provider = 'Startup'
        $app.Category = 'Автозагрузка'
        $app.Key = 'Software\Microsoft\Windows\CurrentVersion\Run'
        $app.Kind = 'StartupCommand'
        $app.TargetPresent = $false
        $app.Target = $null
        $app.RequiresPresent = $true
        $app.Risk = 'conditional'
        $app.Profiles = @()
        $app.Dependencies = 'Проверенная стандартная запись текущего пользователя и подписанный исполняемый файл'
        $app.Verification = 'Сверить Run после удаления и проверить следующий вход в Windows'
        $app.Recovery = 'Вернуть точную исходную команду после повторной проверки пути и подписи'
        $app.Benefit = 'Убирает запуск приложения и связанное с ним потребление CPU, памяти и диска при входе'
        $app.Caveat = if ($app.Id -eq 'startup-onedrive') {
            'Синхронизация и резервное копирование начнутся после ручного запуска OneDrive.'
        } else { 'Программу потребуется открыть вручную. Её настройки могут снова создать запись.' }
        $rules += $app
        if ($app.Id -in @('startup-steam','startup-spotify','startup-epic')) {
            $task = $app.Clone()
            $task.Id = $app.Id.Replace('startup-','task-logon-')
            $task.Name = "$($app.Application): отключить проверенное задание входа"
            $task.Provider = 'Task'
            $task.Category = 'Планировщик'
            $task.Access = 'Administrator'
            $task.Kind = 'TaskEnabled'
            $task.TargetPresent = $true
            $task.Target = 0
            $task.Dependencies = 'Единственное интерактивное задание входа текущего пользователя с подписанным приложением'
            $task.Verification = 'Сверить идентичность определения задания и его Enabled'
            $task.Recovery = 'Вернуть Enabled только исходному неизменённому заданию'
            $rules += $task
        }
        if ($app.Id -in @('startup-steam','startup-spotify','startup-epic')) {
            $shortcut = $app.Clone()
            if ($app.Id -eq 'startup-epic') { $shortcut.Introduced = 'Alpha6' }
            $shortcut.Id = $app.Id.Replace('startup-','folder-startup-')
            $shortcut.Name = "$($app.Application): убрать проверенный ярлык из папки автозагрузки"
            $shortcut.Provider = 'StartupFolder'
            $shortcut.Kind = 'FolderEnabled'
            $shortcut.TargetPresent = $true
            $shortcut.Target = 0
            $shortcut.Dependencies = 'Один проверенный .lnk в папке Startup текущего пользователя'
            $shortcut.Verification = 'Сверить отсутствие ярлыка в Startup и сохранение исходных байтов'
            $shortcut.Recovery = 'Вернуть исходный ярлык без перезаписи нового'
            $rules += $shortcut
        }
    }
    $rules += @{
        Id = 'power-balanced'; Name = 'Вернуть сбалансированную схему вместо высокой производительности'
        Category = 'Питание'; Provider = 'Power'; Access = 'Administrator'; Risk = 'conditional'; Resource = 'active-power-scheme'
        Kind = 'PowerScheme'; Target = '381b4222-f694-41f0-9685-ff5bb260df2e'; StartingValue = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
        Profiles = @(); Purposes = @('General', 'Media', 'Office', 'Gaming')
        Benefit = 'Позволяет штатно снижать энергопотребление при лёгкой нагрузке'
        Caveat = 'Пиковая производительность и периоды сна зависят от параметров существующей схемы.'
        Dependencies = 'Обе штатные схемы, чтение powercfg и права администратора'
        Verification = 'Проверить GUID активной схемы через powercfg'
        Recovery = 'Вернуть исходную существующую схему, если активная схема не менялась вручную'
    }
    $rules += @{
        Id = 'power-saver-battery'; Name = 'Экономия энергии на ноутбуке от аккумулятора'
        Category = 'Питание'; Provider = 'Power'; Access = 'Administrator'; Risk = 'conditional'; Resource = 'active-power-scheme'; BatteryOnly = $true
        Kind = 'PowerScheme'; Target = 'a1841308-3541-4fab-bc81-f71556f20b4a'; StartingValue = '381b4222-f694-41f0-9685-ff5bb260df2e'
        Profiles = @(); Purposes = @('General', 'Media', 'Office')
        Benefit = 'Использует существующую схему экономии при питании от батареи'
        Caveat = 'Может снизить отзывчивость. Схема останется активной после подключения зарядки до ручного переключения или восстановления.'
        Dependencies = 'Подтверждённое питание от батареи, две штатные схемы и права администратора'
        Verification = 'Проверить GUID активной схемы через powercfg'
        Recovery = 'Вернуть исходную существующую схему, если активная схема не менялась вручную'
    }
    $rules += @{
        Id = 'power-balanced-ac'; Introduced = 'Alpha6'; Name = 'Ноутбук от сети: вернуть сбалансированную схему'
        Category = 'Питание'; Provider = 'Power'; Access = 'Administrator'; Risk = 'conditional'; Resource = 'active-power-scheme'; ExternalPowerOnly = $true
        Kind = 'PowerScheme'; Target = '381b4222-f694-41f0-9685-ff5bb260df2e'; StartingValue = 'a1841308-3541-4fab-bc81-f71556f20b4a'
        Profiles = @(); Purposes = @('Media','Office','Gaming')
        Benefit = 'Возвращает обычную отзывчивость ноутбука после подключения питания'
        Caveat = 'Сбалансированная схема останется активной после отключения сети, пока её не переключат.'
        Dependencies = 'Известное питание от сети на устройстве с батареей, две штатные схемы и права администратора'
        Verification = 'Проверить GUID через powercfg'
        Recovery = 'Вернуть исходную схему энергосбережения'
    }
    $rules += @{
        Id = 'search-manual-hdd'; Name = 'Windows Search: запуск по требованию на HDD'
        Category = 'Службы'; Provider = 'Service'; ServiceName = 'WSearch'; Access = 'Administrator'; Risk = 'conditional'; Experimental = $true
        Kind = 'ServiceMode'; Target = 'Manual'; StartingValue = 'DelayedAuto'
        Profiles = @(); Purposes = @('General', 'Gaming')
        Dependencies = 'Legacy, исправный системный HDD, подтверждённый ввод-вывод индексатора и отсутствие зависимых служб'
        Benefit = 'Убирает отложенный автоматический запуск индексатора. Windows или приложение всё ещё могут запустить службу.'
        Caveat = 'Поиск по файлам и почте может стать медленнее. Текущий процесс не останавливается; сравнивайте после перезапуска.'
        Verification = 'Прочитать тип запуска из SCM и проверить поиск после загрузки'
        Recovery = 'Вернуть отложенный автоматический запуск, если он не был изменён независимо'
    }
    $rules += @{
        Id = 'sysmain-manual-hdd'; Name = 'SysMain: запуск по требованию на HDD'
        Category = 'Службы'; Provider = 'Service'; ServiceName = 'SysMain'; Access = 'Administrator'; Risk = 'conditional'; Experimental = $true
        Kind = 'ServiceMode'; Target = 'Manual'; StartingValue = @('Automatic','DelayedAuto')
        Profiles = @(); Purposes = @('General','Gaming')
        Dependencies = 'Legacy, исправный системный HDD, отдельный активный процесс SysMain и отсутствие зависимых служб'
        Benefit = 'Позволяет сравнить работу HDD до и после отмены автоматического запуска SysMain'
        Caveat = 'Кэширование может замедлиться. Служба в текущем сеансе не останавливается.'
        Verification = 'Проверить тип запуска и повторить холодный запуск приложений'
        Recovery = 'Вернуть исходный автоматический или отложенный запуск'
    }
    foreach ($values in $rules) {
        $rule = $common.Clone()
        foreach ($entry in $values.GetEnumerator()) { $rule[$entry.Key] = $entry.Value }
        if (-not $rule.ContainsKey('Purposes')) { $rule.Purposes = @('General', 'Media', 'Office', 'Gaming') }
        if ($rule.Id -in @('edge-startup-boost','edge-background','chrome-background','delivery-no-peers','startup-steam','startup-spotify')) {
            $rule.RuleRevision = 2
        }
        if (-not $rule.ContainsKey('RuleRevision')) { $rule.RuleRevision = 1 }
        if (-not $rule.ContainsKey('Resource')) { $rule.Resource = $rule.Id }
        [pscustomobject]$rule
    }
}

function Test-YtfRulePlatform($Rule, $Platform) {
    return ($Platform.Supported -and $Platform.Build -ge $Rule.MinBuild -and
        $Platform.Build -le $Rule.MaxBuild -and $Platform.Architecture -in $Rule.Architectures)
}

function Get-YtfTarget($Rule, $Current) {
    if (-not $Rule.TargetPresent) { return [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null } }
    $target = [pscustomobject]@{ Exists = $true; Kind = $Rule.Kind; Value = $Rule.Target }
    if ($Rule.Kind -in @('TaskEnabled','FolderEnabled')) {
        $target | Add-Member -NotePropertyName Binding -NotePropertyValue $Current.Binding
    }
    return $target
}

function Get-YtfCurrentStatus($Rule, $Current, $Target) {
    if ($Current.Blocked) { return $Current.Blocked }
    if (-not $Current.KeyExists) { return 'missing-key' }
    if (-not (Test-YtfSnapshot $Rule $Current)) { return 'unexpected-value' }
    if ($Rule.RequiresPresent -and -not $Current.Exists) { return 'not-present' }
    if (Test-YtfSameState $Current $Target) { return 'already-set' }
    if ($Current.Managed) { return 'managed' }
    if ($Current.Eligibility) { return $Current.Eligibility }
    return 'ready'
}

function New-YtfPlan($Platform, [string]$Preset, [string]$Purpose, $Adapter, $Diagnostics) {
    foreach ($rule in Get-YtfRules) {
        $target = Get-YtfTarget $rule
        $current = $null
        $status = 'unsupported'
        if (Test-YtfRulePlatform $rule $Platform) {
            try {
                $current = & $Adapter.Read $rule $Adapter
                $target = Get-YtfTarget $rule $current
                $status = Get-YtfCurrentStatus $rule $current $target
                if ($status -eq 'ready' -and $rule.Experimental -and $Preset -notin @('Legacy','Custom')) { $status = 'experimental-profile' }
            } catch { $status = 'read-failed' }
        }
        $relevant = ($Purpose -in $rule.Purposes -or ($Preset -eq 'Custom' -and -not $rule.Experimental)) -and
            (-not $rule.Experimental -or $Preset -in @('Legacy','Custom'))
        $profileDefault = $rule.Risk -eq 'low' -and $Preset -in $rule.Profiles
        $reason = if ($profileDefault) { 'Предлагается в выбранном аппаратном пресете.' }
            else { 'Доступно по ручному выбору.' }
        if ($rule.Risk -eq 'conditional') { $reason = 'Требуется отдельное согласие.' }
        $recommended = $false
        if ($status -eq 'ready' -and $relevant -and $Preset -ne 'Custom') {
            $action = Get-YtfRecommendationReason $rule $Preset $Purpose $Diagnostics
            if ($action) { $recommended = $true; $reason = $action }
        }
        [pscustomobject]@{
            Rule = $rule
            Current = $current
            Target = $target
            Status = $status
            Suggested = ($status -eq 'ready' -and $relevant -and $profileDefault)
            Recommended = $recommended
            Relevant = $relevant
            Reason = $reason
        }
    }
}

function Get-YtfRecommendationReason($Rule, [string]$Preset, [string]$Purpose, $Diagnostics) {
    $apps = @($Diagnostics.BackgroundApps)
    $pressure = $Diagnostics.Recommendation.Pressure
    if ($Rule.Provider -in @('Startup','Task','StartupFolder')) {
        $uses = if ($Rule.Uses) { $Rule.Uses } else {
            switch ($Rule.Application) {
                Steam { @('Gaming') }
                Spotify { @('Media','General') }
            }
        }
        if ($Purpose -in $uses -or ($Rule.Application -in @('OneDrive','Teams') -and $Preset -eq 'Standard')) { return }
        $names = switch ($Rule.Application) {
            Epic { 'EpicGamesLauncher' }
            GOG { 'GalaxyClient' }
            default { $Rule.Application }
        }
        if ($Preset -ne 'Standard' -or @($apps | Where-Object Name -in @($names)).Count) {
            return "Обнаружен запуск при входе. В профиле $Purpose проверьте, нужна ли эта программа сразу после входа."
        }
    }
    if ($Rule.Id -in @('edge-background','chrome-background','edge-startup-boost')) {
        $process = if ($Rule.Application -eq 'Edge') { 'msedge' } else { 'chrome' }
        if (@($apps | Where-Object { $_.Name -eq $process -and $_.BackgroundOnly }).Count) {
            return 'Процессы браузера замечены без окна. Если фоновые уведомления не нужны, можно сократить нагрузку.'
        }
    }
    if ($Rule.Id -in @('edge-sleeping-tabs','edge-sleeping-tabs-5m','chrome-memory-saver') -and $pressure -and $Preset -in @('Lightweight','Legacy')) {
        if ($Rule.Id -ne 'edge-sleeping-tabs-5m' -or $Preset -eq 'Legacy') { return 'Замер показывает давление на память. Рассмотрите освобождение памяти неактивных вкладок.' }
    }
    if ($Rule.Id -eq 'game-background-recording' -and $Purpose -eq 'Gaming') {
        return 'Фоновая запись активна. Отключайте её отдельно, только если сохранение моментов не используется.'
    }
    if ($Rule.Experimental -and $Preset -eq 'Legacy') { return 'Системный HDD и наблюдаемый ввод-вывод подходят для сравнения после перезагрузки.' }
    if ($Rule.Id -eq 'power-saver-battery' -and $Purpose -eq 'Media' -and $Diagnostics.ComputerType -eq 'Mobile') {
        return 'Ноутбук работает от батареи. Проверьте, хватает ли производительности для просмотра.'
    }
    if ($Rule.Id -eq 'power-balanced' -and $Purpose -in @('General','Office') -and $Preset -ne 'Standard') {
        return 'Обнаружена схема высокой производительности. Для повседневной нагрузки доступна сбалансированная.'
    }
    if ($Rule.Id -eq 'power-balanced-ac' -and $Purpose -in @('Media','Office','Gaming')) {
        return 'Ноутбук подключён к сети, при этом активна схема экономии энергии.'
    }
    if ($Rule.Id -eq 'edge-energy-saver' -and $Diagnostics.ComputerType -eq 'Mobile' -and @($apps | Where-Object Name -eq 'msedge').Count) {
        return 'Edge обнаружен на ноутбуке. При низком заряде можно сократить фоновую работу браузера.'
    }
    if ($Rule.Id -eq 'defender-scheduled-low-priority' -and $Preset -ne 'Standard' -and $Diagnostics.Metrics.CpuPercent -ge 55) {
        return 'CPU заметно загружен. Плановые проверки можно оставить на низком приоритете.'
    }
}
