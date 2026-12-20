#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$script:rcChecks = 0
function Assert-RC($Condition,[string]$Name) {
    if (-not $Condition) { throw "FAILED: $Name" }
    $script:rcChecks++
    "ok $script:rcChecks - $Name"
}
function Test-RCScriptSyntax([string]$Path) {
    $tokens = $null
    $parseErrors = $null
    $tree = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors) { throw ($parseErrors -join [Environment]::NewLine) }
    foreach ($table in $tree.FindAll({ param($node) $node -is [System.Management.Automation.Language.HashtableAst] }, $true)) {
        foreach ($pair in $table.KeyValuePairs) {
            if ($pair.Item2 -is [System.Management.Automation.Language.IfStatementAst]) {
                throw ('Use a subexpression or variable for a conditional hashtable value: {0}:{1}' -f $Path, $pair.Item2.Extent.StartLineNumber)
            }
        }
    }
}
$sources = @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter '*.ps1')
foreach ($source in $sources) { Test-RCScriptSyntax $source.FullName }
Assert-RC ($sources.Count -gt 15) 'compatibility guard covers source files, generators and test scripts'

foreach ($module in 'Platform','Adapters','Startup','Engine','Catalog','Diagnostics','Console','Reports','Maintenance','Wizard') {
    . (Join-Path $root "Setup/$module.ps1")
}
. (Join-Path $root 'Catalog/Applications.ps1')
$rules = @(Get-YtfRules)
Assert-RC ($rules.Count -eq 40 -and @($rules.Id | Select-Object -Unique).Count -eq 40 -and
    @($rules.Provider | Select-Object -Unique).Count -eq 9) '40 distinct reversible actions across nine providers'
$invalid = @($rules | Where-Object {
    -not ($_.Benefit -and $_.Dependencies -and $_.Verification -and $_.Recovery -and $_.Caveat -and $_.Resource) -or
    $_.MinBuild -ne 19045 -or $_.MaxBuild -ne 19045 -or
    $_.Risk -notin 'low','conditional' -or $_.Access -notin 'CurrentUser','Administrator'
})
Assert-RC (-not $invalid.Count) 'all rules describe applicability, risks, verification and rollback'
$apps = @(Read-YtfAppCatalog (Join-Path $root 'Catalog/apps.json'))
Assert-RC (@($apps.kind | Select-Object -Unique).Count -eq 3) 'catalog includes reviewed ZIP, MSI and EXE packages'
& {
    function Get-YtfDiagnosticProbe([string]$Name, [scriptblock]$Probe, $Problems) {
        switch ($Name) {
            'cpu-load' { [pscustomobject]@{ PercentProcessorTime = 0 } }
            'commit-load' {
                [pscustomobject]@{ AvailableMBytes = 256; CommittedBytes = 512MB; CommitLimit = 1GB; PagesInputPersec = 0 }
            }
        }
    }
    $inventory = @{
        OperatingSystem = @{ TotalVisibleMemorySize = 2048 * 1024; FreePhysicalMemory = 256 * 1024 }
        PageFileUsedMiB = 0
    }
    $sample = Get-YtfMetrics (New-Object 'System.Collections.Generic.List[object]') -Samples 1 -Inventory $inventory
    Assert-RC ($sample.CpuPercent -is [double] -and $sample.CpuPercent -eq 0 -and $null -eq $sample.DiskBytesPerSecond -and
        $sample.UsedRamMiB -eq 1792 -and $sample.CommittedMiB -eq 512 -and $sample.CommitLimitMiB -eq 1024 -and
        $sample.PageInputPerSecond -eq 0 -and $sample.PageFileUsedMiB -eq 0 -and $null -eq $sample.SystemFreeBytes) 'partial samples keep numeric zero, measured values and missing data distinct'
}
$comparison = Compare-YtfMetrics @{ CpuPercent = 0; DiskBytesPerSecond = 0 } @{ CpuPercent = 2.5 }
Assert-RC ($comparison.CpuPercent.Delta -is [double] -and $comparison.CpuPercent.Delta -eq 2.5 -and
    $comparison.CpuPercent.Evidence -ceq 'observed' -and $null -eq $comparison.DiskBytesPerSecond.Delta -and
    $comparison.DiskBytesPerSecond.Evidence -ceq 'unavailable') 'comparison preserves numeric double and null when a sample is missing'
$catalogPath = Join-Path $root 'Catalog/apps.json'
& {
    function ConvertFrom-Json {
        [CmdletBinding()]
        param([Parameter(ValueFromPipeline = $true)][string]$InputObject)
        process {
            # Windows PowerShell 5.1 emits a top-level JSON array as one pipeline object.
            [object[]]$decoded = Microsoft.PowerShell.Utility\ConvertFrom-Json -InputObject $InputObject
            Write-Output -NoEnumerate $decoded
        }
    }
    $desktopApps = @(Read-YtfAppCatalog $catalogPath)
    Assert-RC ($desktopApps.Count -eq 8 -and ($desktopApps.id -join ',') -ceq ($apps.id -join ',')) 'catalog accepts the Windows PowerShell 5.1 JSON-array pipeline shape'
}
$seven = $apps | Where-Object id -eq '7zip'
$exe = Get-YtfInstallerCommand $seven 'C:\Temp\setup.exe' 'E:\Yehor Tools\7zip'
Assert-RC ($exe.File -ceq 'C:\Temp\setup.exe' -and $exe.Arguments -ceq '/S /D="E:\Yehor Tools\7zip"' -and
    $seven.variants.x86.bytes -eq 1359350 -and $seven.variants.x64.bytes -eq 1659704) '7-Zip EXE pins and official silent flags are exact'
$rejected = $false
try { Get-YtfInstallerCommand $seven 'C:\Temp\bad"name.exe' 'E:\Library' } catch { $rejected = $true }
Assert-RC $rejected 'installer argument delimiter is rejected'
$platform = [pscustomobject]@{ Supported = $true; Architecture = 'x64'; Build = 19045; IsAdmin = $true }
$owner = '12345678-1234-1234-1234-123456789abc/S-1-5-21-1070'
$rev = 'b' * 40
$temp = Join-Path ([IO.Path]::GetTempPath()) ('ytf-rc-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($temp)
try {
    $fixture = Join-Path $temp 'one-app.json'
    ConvertTo-Json -InputObject @($apps[0]) -Depth 8 | Set-Content -LiteralPath $fixture -Encoding UTF8
    $one = @(Read-YtfAppCatalog $fixture)
    Assert-RC ($one.Count -eq 1 -and $one[0].id -ceq $apps[0].id) 'a single catalog application is counted even as a scalar JSON result'
    Set-Content -LiteralPath $fixture -Encoding UTF8 -Value '[]'
    $emptyRejected = $false
    try { Read-YtfAppCatalog $fixture } catch { $emptyRejected = $_.Exception.Message -ceq 'empty-application-catalog' }
    Assert-RC $emptyRejected 'empty catalog is refused explicitly'
    $archiveReceived = Join-Path $temp 'never-downloaded.zip'
    $invalidUriRejected = $false
    try { Receive-YtfPackage 'http://localhost/fixture.zip' $archiveReceived 1 } catch {
        $invalidUriRejected = $_.Exception.Message -ceq 'unsafe-redirect'
    }
    Assert-RC ($invalidUriRejected -and -not (Test-Path -LiteralPath $archiveReceived)) 'framework HTTP and linked-token setup runs before rejecting an unsafe URL without network access'

    $application = $apps | Where-Object id -eq 'vlc'
    $library = Join-Path $temp 'Library'
    $setup = Join-Path $temp 'Setup'
    [void][IO.Directory]::CreateDirectory($setup)
    $state = Join-Path $temp 'wizard-active.json'
    $mock = @{ Boot = 'first-boot'; Installs = 0; Maintains = 0; Verify = 0; Retry = 0 }
    $services = @{
        Install = { param($app,$run,$started) & $started; $mock.Installs++; [pscustomobject]@{ Status = 'ok'; Code = 'restart-required' } }.GetNewClosure()
        Maintain = { param($action) $mock.Maintains++ }.GetNewClosure()
        Detect = { param($package,$run) $mock.Verify++; 'installed-path' }.GetNewClosure()
        ReadBoot = { $mock.Boot }.GetNewClosure()
        Retry = { param($app) $mock.Retry++; $false }.GetNewClosure()
        Measure = { param($run) @{ SystemFreeBytes = 2048 } }
    }
    $maintenance = [pscustomobject]@{ Drive='D'; Action='Defrag'; VolumeId='volume-1'; DiskId='disk-1'; Status='pending'; Code='selected' }
    $run = New-YtfWizardSession $platform $owner $rev Legacy Media $library @() @($application) @{ SystemFreeBytes = 4096 } $maintenance $mock.Boot
    Save-YtfWizard $state $run
    $mock.Boot = 'installer-boot'
    $pending = Resume-YtfWizard $run $state $setup $platform @{} $apps $services
    Assert-RC (-not $pending -and $run.Apps[0].Status -eq 'waiting-reboot' -and $mock.Installs -eq 1 -and $mock.Maintains -eq 1 -and $run.BootToken -eq 'installer-boot') 'maintenance runs once and MSI pauses the wizard for reboot'
    $reload = Read-YtfWizard $state $platform $owner $rev
    $pending = Resume-YtfWizard $reload $state $setup $platform @{} $apps $services
    Assert-RC (-not $pending -and $mock.Installs -eq 1 -and $mock.Verify -eq 0 -and $mock.Maintains -eq 1) 'same boot cannot repeat the installer or its verification'
    $mock.Boot = 'second-boot'
    $report = Resume-YtfWizard $reload $state $setup $platform @{} $apps $services
    Assert-RC ($report.Details.Applications[0].Code -eq 'verified-after-reboot' -and $mock.Verify -eq 1 -and
        $mock.Installs -eq 1 -and $report.Details.Maintenance.Status -eq 'ok' -and -not $report.Details.Maintenance.VolumeId) 'new boot verifies installed executable without repeating disk maintenance'
    $interruptedMaintenance = [pscustomobject]@{ Drive='D'; Action='Defrag'; VolumeId='unit'; DiskId='disk'; Status='running'; Code='selected' }
    $run = New-YtfWizardSession $platform $owner $rev Legacy Media $library @() @() @{} $interruptedMaintenance $mock.Boot
    $run.Phase = 'Maintaining'
    $report = Resume-YtfWizard $run $state $setup $platform @{} $apps $services
    Assert-RC ($report.Details.Maintenance.Code -eq 'interrupted-result-unknown' -and $mock.Maintains -eq 1) 'interrupted irreversible maintenance never repeats automatically'
    $run = New-YtfWizardSession $platform $owner $rev Lightweight Media $library @() @($application) @{} $null $mock.Boot
    $run.Phase = 'Installing'
    $run.Apps[0].Status = 'downloading'
    $services.Install = { param($app,$run,$started) & $started; [pscustomobject]@{ Status = 'ok'; Code = 'verified-path' } }
    $report = Resume-YtfWizard $run $state $setup $platform @{} $apps $services
    Assert-RC ($report.Details.Applications[0].Status -eq 'ok' -and $mock.Retry -eq 0) 'an interrupted download can restart without an ambiguous installer retry'
    $run = New-YtfWizardSession $platform $owner $rev Legacy General $library @() @() @{}
    $run.Schema = 1
    $run.Version = '0.1.0-alpha.6'
    Save-YtfWizard $state $run
    Assert-RC (Read-YtfWizard $state $platform $owner ('c' * 40)).DifferentRelease 'previous Alpha wizard state can be read and cancelled independently of its settings journal'

    $run = New-YtfWizardSession $platform $owner $rev Standard Office $library @() @($application) @{ SystemFreeBytes = 4096 }
    $cancelled = Save-YtfWizardResult $run $setup $platform $null 'cancelled'
    Assert-RC ($cancelled.Details.Outcome -eq 'cancelled' -and $cancelled.Details.Applications[0].Status -eq 'pending' -and $cancelled.Metrics.SystemFreeBytes.Evidence -eq 'unavailable' -and
        $null -eq $cancelled.Details.Maintenance -and $null -eq $cancelled.Metrics.SystemFreeBytes.Delta) 'cancelled report preserves remaining package state and an unavailable post-sample'

    $testPackage = Join-Path $temp 'YehorToolsForWin-Test.ps1'
    $cache = Join-Path $temp 'cache'
    $engine = (Get-Process -Id $PID).Path
    $generator = Join-Path $root 'Tools/New-OfflinePackage.ps1'
    $generatorBytes = [IO.File]::ReadAllBytes($generator)
    Assert-RC ([BitConverter]::ToString($generatorBytes, 0, 3) -ceq 'EF-BB-BF') 'localized offline template is decoded as UTF-8 by Windows PowerShell'
    $null = & $engine -NoProfile -NonInteractive -File $generator -Revision $rev -OutputPath $testPackage
    Assert-RC ($LASTEXITCODE -eq 0 -and [IO.File]::Exists($testPackage)) 'offline package builds in a clean PowerShell process'
    Test-RCScriptSyntax $testPackage
    $entry = Get-Content -LiteralPath $testPackage -Raw
    $load = $entry.IndexOf("Add-Type -AssemblyName System.IO.Compression`n", [StringComparison]::Ordinal)
    $open = $entry.IndexOf('[IO.Compression.ZipArchive]::new', [StringComparison]::Ordinal)
    Assert-RC ($load -ge 0 -and $open -gt $load) 'offline entry loads the framework assembly before opening its ZIP archive'
    $output = & $engine -NoProfile -NonInteractive -File $testPackage -SelfTest -InstallRoot $cache
    Assert-RC ($LASTEXITCODE -eq 0 -and $output.Count -eq 3 -and
        $output[0] -like 'Syntax: 15/15 PowerShell files*' -and $output[1] -ceq 'Catalog OK (no installation). Applications: 8' -and
        $output[2] -ceq 'YehorSetup: 40 rules' -and
        (Test-Path -LiteralPath (Join-Path $cache "$rev/Catalog/release-files.json"))) 'offline package parses all 15 files and runs both basic checks in a clean process'
    $rerun = & $engine -NoProfile -NonInteractive -File $testPackage -SelfTest -InstallRoot $cache
    Assert-RC ($LASTEXITCODE -eq 0 -and $rerun.Count -eq 3) 'offline package reuses a verified version'
    [IO.File]::WriteAllText((Join-Path $cache "$rev/Bootstrap.ps1"),'throw "untrusted"')
    $rejected = $false
    try { & $testPackage -SelfTest -InstallRoot $cache } catch { $rejected = $_.Exception.Message -notlike '*untrusted*' }
    Assert-RC $rejected 'offline entry refuses a modified cached bootstrap'
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
"RC1: $script:rcChecks checks passed"
