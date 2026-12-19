#requires -Version 5.1
[CmdletBinding()]
param([string]$StateRoot, [switch]$Approve)
$ErrorActionPreference = 'Stop'
if (-not $Approve) { throw 'Для восстановления последней активной операции требуется -Approve.' }
if (-not $StateRoot) { $StateRoot = Join-Path $env:LOCALAPPDATA 'YehorToolsForWin/Setup' }
foreach ($module in @('Platform', 'Adapters', 'Engine', 'Catalog')) {
    . (Join-Path $PSScriptRoot "Setup/$module.ps1")
}
Invoke-YtfRestore (Get-YtfPlatform) ([IO.Path]::GetFullPath($StateRoot)) (Get-YtfOwner) (New-YtfAdapter)
