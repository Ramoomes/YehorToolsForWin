function Resolve-YtfVolumeAction($Volume, $Disk, [bool]$HasUncorrectedErrors) {
    if ($Volume.DriveType -notin @('Fixed',3) -or $Volume.FileSystem -ne 'NTFS' -or
        $Volume.HealthStatus -ne 'Healthy' -or $Disk.HealthStatus -ne 'Healthy' -or $HasUncorrectedErrors) { return }
    if ($Disk.MediaType -eq 'SSD') { return 'ReTrim' }
    if ($Disk.MediaType -eq 'HDD' -and $Disk.BusType -ne 'NVMe' -and $Volume.Size -gt 0 -and
        $Volume.SizeRemaining / $Volume.Size -ge 0.15) { return 'Defrag' }
}

function Get-YtfVolumePlan([char]$DriveLetter) {
    if ($DriveLetter -notmatch '^[A-Za-z]$') { throw 'invalid-drive-letter' }
    if (-not (Test-YtfAdmin) -or -not (Test-YtfUnmanagedComputer)) { throw 'Для обслуживания нужен локальный администратор на неуправляемом ПК.' }
    $volume = Get-Volume -DriveLetter $DriveLetter -ErrorAction Stop
    $disk = Get-YtfSystemPhysicalDisk ("$DriveLetter" + ':')
    if (-not $disk) { throw 'physical-disk-unknown' }
    $errors = $false
    try {
        $counters = $disk | Get-StorageReliabilityCounter -ErrorAction Stop
        $errors = ($counters.ReadErrorsUncorrected -gt 0 -or $counters.WriteErrorsUncorrected -gt 0)
    } catch { Write-Verbose 'Счётчики надёжности доступны не для всех накопителей.' }
    $action = Resolve-YtfVolumeAction $volume $disk $errors
    [pscustomobject]@{
        Drive = $DriveLetter
        ReadOnlyAnalysisAllowed = ($volume.DriveType -in @('Fixed',3) -and $volume.FileSystem -eq 'NTFS' -and
            $volume.HealthStatus -eq 'Healthy' -and $disk.HealthStatus -eq 'Healthy' -and -not $errors -and $disk.MediaType -in @('SSD','HDD') -and
            -not ($disk.MediaType -eq 'HDD' -and $disk.BusType -eq 'NVMe'))
        Action = $action
        Media = $disk.MediaType
        Bus = $disk.BusType
        VolumeHealth = $volume.HealthStatus
        DiskHealth = $disk.HealthStatus
        UncorrectedErrors = $errors
        FreeGiB = [Math]::Round($volume.SizeRemaining / 1GB, 1)
        Rollback = 'unavailable'
    }
}

function Invoke-YtfVolumeMaintenance([char]$DriveLetter, [switch]$Analyze) {
    $plan = Get-YtfVolumePlan $DriveLetter
    if ($Analyze) {
        if (-not $plan.ReadOnlyAnalysisAllowed) { throw 'drive-analysis-ineligible' }
        Optimize-Volume -DriveLetter $DriveLetter -Analyze -Verbose -ErrorAction Stop
        return
    }
    switch ($plan.Action) {
        ReTrim { Optimize-Volume -DriveLetter $DriveLetter -ReTrim -Verbose -ErrorAction Stop }
        Defrag { Optimize-Volume -DriveLetter $DriveLetter -Defrag -Verbose -ErrorAction Stop }
        default { throw 'drive-maintenance-ineligible' }
    }
}

function Test-YtfOldTemporaryFile($Entry, [DateTime]$Cutoff) {
    return ($null -ne $Entry -and -not $Entry.PSIsContainer -and $Entry.Name -match '^[A-Za-z0-9_ .()-]{1,100}\.tmp$' -and
        -not ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $Entry.LastWriteTimeUtc -lt $Cutoff)
}

function Get-YtfTempCandidates([string]$Directory) {
    if (-not (Test-YtfDirectoryChain $Directory)) { throw 'temp-directory-unavailable' }
    $cutoff = [DateTime]::UtcNow.AddDays(-14)
    Get-ChildItem -LiteralPath $Directory -File -Force -ErrorAction Stop | Select-Object -First 1000 |
        Where-Object { Test-YtfOldTemporaryFile $_ $cutoff } |
        Select-Object -First 30 Name, Length, LastWriteTimeUtc
}

function Move-YtfTempToRecycleBin([string]$Directory, [string]$Name) {
    if ($Name -notmatch '^[A-Za-z0-9_ .()-]{1,100}\.tmp$' -or -not (Test-YtfDirectoryChain $Directory)) { throw 'temp-file-not-allowed' }
    if ((New-Object IO.DriveInfo([IO.Path]::GetPathRoot($Directory))).DriveType -ne 'Fixed') { throw 'temp-file-not-on-fixed-disk' }
    $path = Join-Path $Directory $Name
    $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if (-not (Test-YtfOldTemporaryFile $file ([DateTime]::UtcNow.AddDays(-14)))) { throw 'temp-file-changed-or-too-recent' }
    # Fail if an application is currently using the file. The OS still owns the final recycle operation.
    $probe = [IO.File]::Open($path, 'Open', 'ReadWrite', 'None')
    $probe.Dispose()
    Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($path, 'OnlyErrorDialogs', 'SendToRecycleBin', 'ThrowException')
    if (Test-Path -LiteralPath $path) { throw 'temp-file-still-present' }
    [pscustomobject]@{ Name = $Name; Bytes = $file.Length; RecycleBinRequested = $true; Rollback = 'unavailable' }
}
