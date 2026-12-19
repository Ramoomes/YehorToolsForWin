#requires -Version 5.1
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$files = [ordered]@{}
foreach ($path in @(
    'Launcher.ps1', 'Catalog/apps.json', 'YehorSetup.ps1', 'Restore-YehorSetup.ps1',
    'Setup/Platform.ps1', 'Setup/Adapters.ps1', 'Setup/Engine.ps1', 'Setup/Catalog.ps1', 'Setup/Diagnostics.ps1',
    'Setup/Console.ps1', 'Setup/Reports.ps1', 'Setup/Startup.ps1', 'Setup/Maintenance.ps1', 'Setup/Wizard.ps1', 'Catalog/Applications.ps1'
)) {
    $files[$path] = (Get-FileHash -LiteralPath (Join-Path $root $path) -Algorithm SHA256).Hash.ToLowerInvariant()
}
$manifest = [ordered]@{ Version = '0.1.0-alpha.6'; Files = $files }
$contents = ($manifest | ConvertTo-Json -Depth 4) -replace '\r\n', "`n"
[IO.File]::WriteAllText((Join-Path $root 'Catalog/release-files.json'), ($contents + "`n"), (New-Object Text.UTF8Encoding($false)))
