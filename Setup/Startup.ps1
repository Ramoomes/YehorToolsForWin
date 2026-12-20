function Get-YtfAccountSid([string]$Account) {
    if ($Account -match '^S-\d(-\d+)+$') { return $Account }
    if (-not $Account) { return }
    try { return ([Security.Principal.NTAccount]::new($Account)).Translate([Security.Principal.SecurityIdentifier]).Value }
    catch { return }
}

function Get-YtfCurrentSid {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try { return $identity.User.Value } finally { $identity.Dispose() }
}

function Test-YtfOwnedLogonTask($Task, [string]$Sid) {
    if (-not $Sid -or $Task.TaskName -notmatch '^[A-Za-z0-9_ .()-]{1,80}$' -or
        $Task.TaskName -in @('.','..') -or $Task.TaskPath -match '(?:^|\\)[.]{1,2}\\' -or
        $Task.TaskPath -notmatch '^(?:\\[A-Za-z0-9_ .()-]+)*\\$' -or $Task.TaskPath -like '\Microsoft\*') { return $false }
    if (@($Task.Actions).Count -ne 1 -or @($Task.Triggers).Count -ne 1 -or
        $Task.Actions[0].CimClass.CimClassName -ne 'MSFT_TaskExecAction' -or
        $Task.Triggers[0].CimClass.CimClassName -ne 'MSFT_TaskLogonTrigger' -or -not $Task.Triggers[0].Enabled) { return $false }
    return ($Task.Settings.Enabled -is [bool] -and
        [string]$Task.Principal.LogonType -in @('Interactive','InteractiveToken','3') -and
        [string]$Task.Principal.RunLevel -in @('Limited','LeastPrivilege','0') -and
        (Get-YtfAccountSid $Task.Principal.UserId) -eq $Sid -and (Get-YtfAccountSid $Task.Triggers[0].UserId) -eq $Sid)
}

function Test-YtfDirectLaunch($Rule, [string]$Executable, [string]$Arguments, [string]$WorkingDirectory) {
    $file = $Executable.Trim('"')
    if ($file -notmatch '^[A-Za-z]:\\[^"\r\n]+$' -or
        ($WorkingDirectory -and $WorkingDirectory.TrimEnd('\') -ine (Split-Path -Parent $file))) { return $false }
    $value = '"' + $file + '"'
    if ($Arguments) { $value += ' ' + $Arguments }
    return (Test-YtfStartupExecutable $Rule $value)
}

function Get-YtfTaskFingerprint([string]$Identity, [xml]$Definition) {
    $settings = $Definition.DocumentElement.ChildNodes | Where-Object LocalName -eq 'Settings' | Select-Object -First 1
    if (-not $settings) { throw 'task-settings-unavailable' }
    $enabled = $settings.ChildNodes | Where-Object LocalName -eq 'Enabled' | Select-Object -First 1
    if ($enabled) { $null = $settings.RemoveChild($enabled) }
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Identity + [char]31 + $Definition.OuterXml)
        return ([BitConverter]::ToString($algorithm.ComputeHash($bytes))).Replace('-','').ToLowerInvariant()
    } finally { $algorithm.Dispose() }
}

function Get-YtfTaskSnapshot($Rule) {
    $name = if ($Rule.Application -eq 'Epic') { 'Epic Games Launcher' } else { $Rule.Application }
    $aliases = @($name, "$name Startup", "$name Logon")
    $sid = Get-YtfCurrentSid
    $matches = @(
        foreach ($task in @(Get-ScheduledTask -TaskName $aliases -ErrorAction SilentlyContinue)) {
            if (-not (Test-YtfOwnedLogonTask $task $sid)) { continue }
            $action = $task.Actions[0]
            if (Test-YtfDirectLaunch $Rule $action.Execute $action.Arguments $action.WorkingDirectory) { $task }
        }
    )
    if ($matches.Count -ne 1) { return [pscustomobject]@{ Blocked = 'scheduled-candidate-unavailable' } }
    $task = $matches[0]
    $xml = Export-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop
    [pscustomobject]@{
        KeyExists = $true; Exists = $true; Kind = 'TaskEnabled'; Value = [int]$task.Settings.Enabled
        Binding = Get-YtfTaskFingerprint ($task.TaskPath + $task.TaskName) $xml
        TaskName = $task.TaskName; TaskPath = $task.TaskPath
        Eligibility = $(if ($task.State -eq 'Running') { 'scheduled-task-running' })
    }
}

function Set-YtfTaskSnapshot($Rule, $Snapshot) {
    $current = Get-YtfTaskSnapshot $Rule
    if (-not $current.KeyExists -or $current.Binding -cne $Snapshot.Binding -or $current.Eligibility) { throw 'task-definition-changed' }
    if ($Snapshot.Value -eq 0) {
        Disable-ScheduledTask -TaskName $current.TaskName -TaskPath $current.TaskPath -ErrorAction Stop | Out-Null
    } else {
        Enable-ScheduledTask -TaskName $current.TaskName -TaskPath $current.TaskPath -ErrorAction Stop | Out-Null
    }
}

function Test-YtfDirectoryChain([string]$Path) {
    if ($Path -notmatch '^[A-Za-z]:\\') { return $false }
    $entry = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (-not $entry.PSIsContainer) { return $false }
    for ($item = $entry; $item; $item = $item.Parent) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
    }
    return $true
}

function Get-YtfShortcutSnapshot($Rule) {
    $startup = [Environment]::GetFolderPath('Startup')
    if (-not $startup -or -not (Test-YtfDirectoryChain $startup)) {
        return [pscustomobject]@{ Blocked = 'startup-folder-unavailable' }
    }
    $hold = Join-Path (Split-Path -Parent $startup) 'YehorTools.DisabledStartup'
    if ((Test-Path -LiteralPath $hold) -and -not (Test-YtfDirectoryChain $hold)) {
        return [pscustomobject]@{ Blocked = 'startup-folder-unavailable' }
    }
    $name = switch ($Rule.Application) {
        Steam { 'Steam.lnk' }
        Spotify { 'Spotify.lnk' }
        Epic { 'Epic Games Launcher.lnk' }
        default { throw 'unsupported-shortcut' }
    }
    $active = Join-Path $startup $name
    $stored = Join-Path $hold $name
    $present = @(Get-Item -LiteralPath @($active,$stored) -Force -ErrorAction SilentlyContinue)
    if ($present.Count -ne 1 -or $present[0].PSIsContainer -or ($present[0].Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        return [pscustomobject]@{ Blocked = 'shortcut-unavailable-or-conflict' }
    }
    $linkFile = $present[0].FullName
    $shell = New-Object -ComObject WScript.Shell
    $link = $null
    try {
        $link = $shell.CreateShortcut($linkFile)
        if (-not (Test-YtfDirectLaunch $Rule $link.TargetPath $link.Arguments $link.WorkingDirectory)) {
            return [pscustomobject]@{ Blocked = 'unrecognized-startup' }
        }
    } finally {
        if ($link) { $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($link) }
        $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    }
    [pscustomobject]@{
        KeyExists = $true; Exists = $true; Kind = 'FolderEnabled'; Value = [int]($linkFile -ieq $active)
        Binding = (Get-FileHash -LiteralPath $linkFile -Algorithm SHA256).Hash.ToLowerInvariant()
        ActivePath = $active; StoredPath = $stored
    }
}

function Set-YtfShortcutSnapshot($Rule, $Snapshot) {
    $current = Get-YtfShortcutSnapshot $Rule
    if (-not $current.KeyExists -or $current.Binding -cne $Snapshot.Binding) { throw 'shortcut-changed' }
    if ($current.Value -eq $Snapshot.Value) { return }
    if ($Snapshot.Value -eq 0) {
        $hold = Split-Path -Parent $current.StoredPath
        $null = [IO.Directory]::CreateDirectory($hold)
        if (-not (Test-YtfDirectoryChain $hold)) { throw 'invalid-storage-directory' }
        [IO.File]::Move($current.ActivePath, $current.StoredPath)
    } else {
        [IO.File]::Move($current.StoredPath, $current.ActivePath)
    }
}
