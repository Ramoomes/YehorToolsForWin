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
        VolumeId = [string]$volume.UniqueId
        DiskId = [string]$disk.UniqueId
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

function Invoke-YtfVolumeMaintenance([char]$DriveLetter, [switch]$Analyze, $ExpectedPlan) {
    $plan = Get-YtfVolumePlan $DriveLetter
    if ($ExpectedPlan -and (-not $plan.VolumeId -or -not $plan.DiskId -or
        $plan.VolumeId -cne $ExpectedPlan.VolumeId -or $plan.DiskId -cne $ExpectedPlan.DiskId -or
        $plan.Action -cne $ExpectedPlan.Action)) { throw 'drive-changed-since-preview' }
    if (-not $Analyze) {
        $power = Get-YtfBatteryState
        if ($power -eq 'Offline' -or ($ExpectedPlan.RequireAc -and $power -ne 'Online')) { throw 'connect-ac-power' }
    }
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

function Test-YtfHddDefragRecommended($ExpectedPlan) {
    if ($ExpectedPlan.Action -ne 'Defrag' -or -not $ExpectedPlan.ReadOnlyAnalysisAllowed -or -not $ExpectedPlan.VolumeId) { return $false }
    $letter = [string]$ExpectedPlan.Drive
    if ($letter -notmatch '^[A-Za-z]$') { return $false }
    $volume = @(Get-CimInstance Win32_Volume -Filter "DriveLetter='$($letter):'" -OperationTimeoutSec 8 -ErrorAction Stop)
    if ($volume.Count -ne 1 -or $volume[0].DeviceID -ine $ExpectedPlan.VolumeId) { return $false }
    $analysis = Invoke-CimMethod -InputObject $volume[0] -MethodName DefragAnalysis -OperationTimeoutSec 60 -ErrorAction Stop
    return ($null -ne $analysis.ReturnValue -and $analysis.ReturnValue -eq 0 -and $analysis.DefragRecommended -eq $true)
}
