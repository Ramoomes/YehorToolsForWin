#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
foreach ($module in 'Console','Diagnostics','Wizard','Engine','Catalog','Reports') {
    . (Join-Path $project "Setup/$module.ps1")
}
$script:checks = 0
function Test-RC2($Condition,[string]$Label) {
    if (-not $Condition) { throw "Failed: $Label" }
    $script:checks++
    "ok $script:checks - $Label"
}

& {
    $cpuQueue = New-Object 'System.Collections.Generic.Queue[object]'
    $cpuQueue.Enqueue(8)
    $cpuQueue.Enqueue($null)
    $cpuQueue.Enqueue(0)
    function Start-Sleep { param($Milliseconds) }
    function Get-YtfDiagnosticProbe([string]$Name,[scriptblock]$Probe,$Problems) {
        if ($Name -eq 'cpu-load' -and $cpuQueue.Count) { [pscustomobject]@{ PercentProcessorTime = $cpuQueue.Dequeue() } }
    }
    $inventory = @{ OperatingSystem = @{ TotalVisibleMemorySize = 4 * 1MB; FreePhysicalMemory = 1MB } }
    $problemList = New-Object 'System.Collections.Generic.List[object]'
    $partial = Get-YtfMetrics $problemList -Samples 3 -Inventory $inventory
    Test-RC2 ($partial.CpuPercent -is [double] -and $partial.CpuPercent -eq 4 -and $partial.CpuSampleCount -eq 2 -and
        $partial.Samples -eq 3 -and $partial.CpuSampleSource -eq 'cim-processor-total') 'partial CPU readings retain zero and valid denominator'
    $comparison = Compare-YtfMetrics $partial @{ CpuPercent = 3; Samples = 3; CpuSampleCount = 3 }
    Test-RC2 ($comparison.CpuPercent.Delta -eq -1 -and $comparison.CpuPercent.Evidence -eq 'partial-sample') 'reports label a comparison that uses partial CPU samples'
    $cpuQueue.Enqueue(999)
    $missing = Get-YtfMetrics $problemList -Samples 1 -Inventory $inventory
    $render = Show-YtfDiagnostics ([pscustomobject]@{ Metrics = $missing; Startup = @() }) 6>&1
    Test-RC2 ($null -eq $missing.CpuPercent -and $missing.CpuSampleCount -eq 0 -and
        ($render -join ' ') -like '*Недоступно*') 'absent CPU readings are printed as unavailable'
}
$machine = [pscustomobject]@{
    Cpu = @([pscustomobject]@{ NumberOfLogicalProcessors = 6 })
    Platform = [pscustomobject]@{ Build = 19045; Supported = $true; Architecture = 'x64'; IsAdmin = $false }
    PhysicalDisks = @([pscustomobject]@{ IsSystemDisk = $true; Media = 'SSD'; Health = 'Healthy' })
    TotalRamMiB = 16297; StartupAvailable = $true; Startup = @(1..13)
    Metrics = [pscustomobject]@{
        AvailableRamMiB = 1520; CommittedMiB = 22699; CommitLimitMiB = 31145; CpuPercent = 82
        CpuSampleCount = 3; Samples = 3; CpuBusySamples = 2; SystemFreeBytes = 4.3GB
    }
}
$recommendation = Get-YtfRecommendation $machine
Test-RC2 ($recommendation.Preset -eq 'Standard' -and $recommendation.Pressure -and
    $recommendation.Bottlenecks.SystemSpace -eq 'low-free-space' -and $recommendation.Bottlenecks.CPU -eq 'repeated-in-sample') 'transient load is reported separately from hardware preset'
$machine.PhysicalDisks[0].Media = 'HDD'
$machine.TotalRamMiB = 4096
$machine.Metrics.AvailableRamMiB = 384
Test-RC2 ((Get-YtfRecommendation $machine).Preset -eq 'Legacy') 'constrained healthy HDD keeps Legacy available'
$machine.PhysicalDisks[0].Health = 'Unhealthy'
Test-RC2 ((Get-YtfRecommendation $machine).Preset -eq 'Lightweight') 'unhealthy HDD does not suggest Legacy'

$zip = @{ kind = 'zip'; variants = @{ x64 = @{ bytes = 10MB } } }
$msi = @{ kind = 'msi'; systemMiB = 50; variants = @{ x64 = @{ bytes = 20MB } } }
$conditional = @{ Rule = @{ Access = 'Administrator'; Risk = 'conditional' } }
$estimate = Get-YtfWizardEstimate @($zip,$msi) @($conditional) $null x64
Test-RC2 ($estimate.DownloadBytes -eq 30MB -and $estimate.LibraryBytes -eq 82MB -and
    $estimate.SystemBytes -eq 50MB -and $estimate.ConditionalCount -eq 1 -and $estimate.RequiresAdmin) 'plan reports downloads, disk budget, conditional settings and rights'
Test-RC2 ((Test-YtfWizardSpace $estimate 82MB 50MB $false) -and -not (Test-YtfWizardSpace $estimate 129MB 129MB $true) -and
    (Test-YtfWizardSpace $estimate 132MB 132MB $true)) 'shared and separate volume estimates preserve the free-space boundary'
Test-RC2 ((Get-YtfUiStatus 'requires-admin') -eq 'необходимы права администратора' -and
    (Get-YtfUiStatus 'shortcut-unavailable-or-conflict') -eq 'ярлык недоступен или обнаружен конфликт' -and
    $conditional.Rule.Access -eq 'Administrator') 'display translation preserves machine-readable status keys'

$state = Join-Path ([IO.Path]::GetTempPath()) ('ytf-rc2-' + [guid]::NewGuid().ToString('N'))
try {
    & {
        $choice = ''
        function Get-YtfOwner { 'fixture' }
        function Get-YtfPreferences { [pscustomobject]@{ Purpose = 'General'; Preset = 'Auto' } }
        function Get-YtfDiagnostics { $machine | Add-Member NoteProperty Recommendation (Get-YtfRecommendation $machine) -Force; $machine }
        function New-YtfAdapter { @{} }
        function Select-YtfWizardMaintenance {}
        function Select-YtfWizardLibrary($Default) { $Default }
        function New-YtfPlan {
            [pscustomobject]@{ Status = 'ready'; Relevant = $true
                Rule = [pscustomobject]@{ Id = 'transparency'; Name = 'Fixture'; Category = 'Test'; Risk = 'low'; Access = 'CurrentUser' }
            }
        }
        function Select-YtfPlan($Rows) { $Rows }
        function Read-Host($Prompt) { if ($Prompt -like '*UAC*') { $choice } }
        $homeDir = Join-Path $state 'Library'
        $settings = @{ State = $state; Library = $homeDir; Platform = $machine.Platform; Revision = ('e' * 40)
            Catalog = @(); SelectApps = {}; CanElevate = $true }
        $result = Start-YtfWizard @settings
        Test-RC2 (-not $result -and -not (Test-Path (Join-Path $state 'wizard-active.json')) -and
            -not (Test-Path (Join-Path $state 'Setup/recovery.json'))) 'leaving before confirmation saves no plan or Windows changes'
        $choice = 'A'
        $result = Start-YtfWizard @settings
        Test-RC2 ($result -ceq 'elevate' -and -not (Test-Path (Join-Path $state 'wizard-active.json'))) 'UAC request dispatches a fresh preview and does not apply the old plan'
    }
    $owner = 'fixture'
    $newRevision = 'e' * 40
    $oldRevision = 'b' * 40
    $file = Join-Path $state 'wizard-active.json'
    $session = New-YtfWizardSession $machine.Platform $owner $oldRevision Standard General $state @() @() @{}
    $session.Version = '0.1.0-rc.1'
    Save-YtfWizard $file $session
    $readback = Read-YtfWizard $file $machine.Platform $owner $newRevision
    Test-RC2 ($readback.DifferentRelease -and $readback.Id -ceq $session.Id) 'RC1 wizard journal stays readable without silently adopting its plan'
} finally {
    if (Test-Path -LiteralPath $state) { Remove-Item -LiteralPath $state -Recurse -Force }
}
"RC2: $script:checks checks passed"
