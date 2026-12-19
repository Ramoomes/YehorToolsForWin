#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$StateRoot, [switch]$Approve,
    [ValidatePattern('^[a-f0-9]{32}$')][string]$TransactionId,
    [ValidatePattern('^[a-z0-9-]+$')][string]$RuleId
)
$ErrorActionPreference = 'Stop'
if (-not $Approve) { throw 'Для восстановления последней активной операции требуется -Approve.' }
if (-not $StateRoot) { $StateRoot = Join-Path $env:LOCALAPPDATA 'YehorToolsForWin/Setup' }
foreach ($module in @('Platform', 'Adapters', 'Startup', 'Engine', 'Catalog', 'Diagnostics')) {
    . (Join-Path $PSScriptRoot "Setup/$module.ps1")
}
Invoke-YtfRestore (Get-YtfPlatform) ([IO.Path]::GetFullPath($StateRoot)) (Get-YtfOwner) (New-YtfAdapter) $TransactionId $RuleId
