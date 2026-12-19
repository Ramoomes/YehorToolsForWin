function Get-YtfRules {
    $common = @{
        MinBuild = 19045
        MaxBuild = 19045
        Architectures = @('x86', 'x64')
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
            Purpose = 'Gaming'
            Risk = 'conditional'
            Benefit = 'Когда запись включена, устраняет работу захвата и записи игрового видео'
            Caveat = 'Фоновый захват и сохранение прошлых игровых моментов станут недоступны.'
        }
    )
    foreach ($values in $rules) {
        $rule = $common.Clone()
        foreach ($entry in $values.GetEnumerator()) { $rule[$entry.Key] = $entry.Value }
        if (-not $rule.ContainsKey('Purpose')) { $rule.Purpose = 'General' }
        [pscustomobject]$rule
    }
}

function Test-YtfRulePlatform($Rule, $Platform) {
    return ($Platform.Supported -and $Platform.Build -ge $Rule.MinBuild -and
        $Platform.Build -le $Rule.MaxBuild -and $Platform.Architecture -in $Rule.Architectures)
}

function New-YtfPlan($Platform, [string]$Preset, [string]$Purpose, $Adapter) {
    foreach ($rule in Get-YtfRules) {
        $target = [pscustomobject]@{ Exists = $true; Kind = $rule.Kind; Value = $rule.Target }
        $current = $null
        $status = 'unsupported'
        if (Test-YtfRulePlatform $rule $Platform) {
            try {
                $current = & $Adapter.Read $rule
                if (-not $current.KeyExists) { $status = 'missing-key' }
                elseif ($current.Managed) { $status = 'managed' }
                elseif ($current.Exists -and -not (Test-YtfSnapshot $rule $current)) { $status = 'unexpected-value' }
                elseif ($rule.Id -eq 'game-background-recording' -and -not $current.Exists) { $status = 'unknown-recording-state' }
                elseif (Test-YtfSameState $current $target) { $status = 'already-set' }
                else { $status = 'ready' }
            } catch { $status = 'read-failed' }
        }
        [pscustomobject]@{
            Rule = $rule
            Current = $current
            Target = $target
            Status = $status
            Suggested = ($status -eq 'ready' -and $rule.Risk -eq 'low' -and $Preset -in $rule.Profiles)
            Relevant = ($rule.Purpose -eq 'General' -or $rule.Purpose -eq $Purpose)
        }
    }
}
