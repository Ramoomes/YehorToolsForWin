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
    )
    foreach ($policy in $browserPolicies) {
        $policy.Provider = 'MachineRegistry'
        $policy.Category = 'Браузеры'
        $policy.Access = 'Administrator'
        $policy.Risk = 'conditional'
        $policy.Kind = 'DWord'
        $policy.Key = if ($policy.Application -eq 'Edge') { 'SOFTWAREPoliciesMicrosoftEdge' } else { 'SOFTWAREPoliciesGoogleChrome' }
        $policy.Profiles = @()
        $policy.Purposes = @('General', 'Media', 'Gaming', 'Office')
        $policy.Dependencies = 'Установленный браузер и локальный ПК без действующей политики'
        $policy.Verification = 'Проверить значение реестра, страницу политик браузера и процессы после закрытия окон'
        $rules += $policy
    }
    $rules += @{
        Id = 'delivery-no-peers'; Name = 'Обновления: скачивать без обмена с другими ПК'
        Category = 'Обновления'; Provider = 'MachineRegistry'; Access = 'Administrator'; Risk = 'conditional'
        Key = 'SOFTWAREPoliciesMicrosoftWindowsDeliveryOptimization'; ValueName = 'DODownloadMode'; Kind = 'DWord'
        Target = 0; Profiles = @(); Purposes = @('General', 'Media', 'Office', 'Gaming')
        Dependencies = 'Локальный ПК без действующей политики Delivery Optimization'
        Verification = 'Проверить режим Delivery Optimization после обновления политик Windows'
        Benefit = 'Исключает фоновую раздачу обновлений другим компьютерам'
        Caveat = 'Обновления продолжают загружаться по HTTP. Локальная сеть может потерять экономию трафика на нескольких ПК.'
    }
    $startupApps = @(
        @{ Id = 'startup-steam'; Name = 'Steam: убрать запуск при входе'; Application = 'Steam'; ValueName = 'Steam'; FileName = 'steam.exe'; Arguments = '-silent'; Publisher = 'Valve( Corp(oration)?.?)?'; Purposes = @('General', 'Media', 'Office', 'Gaming') }
        @{ Id = 'startup-spotify'; Name = 'Spotify: убрать запуск при входе'; Application = 'Spotify'; ValueName = 'Spotify'; FileName = 'Spotify.exe'; Arguments = '(?:--autostart(?: --minimized)?|--minimized)'; Publisher = 'Spotify( AB)?'; Purposes = @('General', 'Media', 'Office', 'Gaming') }
    )
    foreach ($app in $startupApps) {
        $app.Provider = 'Startup'
        $app.Category = 'Автозагрузка'
        $app.Key = 'SoftwareMicrosoftWindowsCurrentVersionRun'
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
        $app.Caveat = 'Программу потребуется открыть вручную. Её настройки могут снова создать запись.'
        $rules += $app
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
    foreach ($values in $rules) {
        $rule = $common.Clone()
        foreach ($entry in $values.GetEnumerator()) { $rule[$entry.Key] = $entry.Value }
        if (-not $rule.ContainsKey('Purposes')) { $rule.Purposes = @('General', 'Media', 'Office', 'Gaming') }
        if (-not $rule.ContainsKey('Resource')) { $rule.Resource = $rule.Id }
        [pscustomobject]$rule
    }
}

function Test-YtfRulePlatform($Rule, $Platform) {
    return ($Platform.Supported -and $Platform.Build -ge $Rule.MinBuild -and
        $Platform.Build -le $Rule.MaxBuild -and $Platform.Architecture -in $Rule.Architectures)
}

function Get-YtfTarget($Rule) {
    if (-not $Rule.TargetPresent) { return [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null } }
    [pscustomobject]@{ Exists = $true; Kind = $Rule.Kind; Value = $Rule.Target }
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
                $status = Get-YtfCurrentStatus $rule $current $target
            } catch { $status = 'read-failed' }
        }
        [pscustomobject]@{
            Rule = $rule
            Current = $current
            Target = $target
            Status = $status
            Suggested = ($status -eq 'ready' -and $rule.Risk -eq 'low' -and $Preset -in $rule.Profiles -and
                ($null -eq $Diagnostics -or $Diagnostics.Recommendation.Preset -ne 'Standard' -or $Preset -eq 'Legacy'))
            Relevant = ($Purpose -in $rule.Purposes)
            Reason = if ($rule.Risk -eq 'conditional') { 'Требуется отдельный выбор и согласие.' }
                elseif ($Preset -in $rule.Profiles) { 'Входит в выбранный аппаратный пресет.' }
                else { 'Доступно вручную; пресет сохраняет текущее поведение.' }
        }
    }
}
