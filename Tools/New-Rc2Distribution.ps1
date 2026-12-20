#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$Revision,
    [string]$OutputPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'Gateway/.rc2-public')
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$destination = [IO.Path]::GetFullPath($OutputPath)
if (Test-Path -LiteralPath $destination) { throw 'Use a new destination folder for each immutable distribution.' }
$bootstrap = Join-Path $root 'Bootstrap.ps1'
$manifestPath = Join-Path $root 'Catalog/release-files.json'
# Bootstrap validates the exact public allowlist and all hashes before staging any file.
& $bootstrap -SelfTest | Out-Host
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($manifest.Version -cne '0.1.0-rc.2') { throw 'An RC2 manifest is required.' }
$stage = $destination + '.' + [guid]::NewGuid().ToString('N') + '.part'
$package = Join-Path $stage "rc2/$Revision"
$encoding = [Text.UTF8Encoding]::new($false)
try {
    [void][IO.Directory]::CreateDirectory($package)
    [IO.File]::Copy($bootstrap, (Join-Path $package 'bootstrap.ps1'))
    [IO.File]::Copy($manifestPath, (Join-Path $package 'manifest.json'))
    $files = [ordered]@{}
    foreach ($entry in $manifest.Files.PSObject.Properties) {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $root $entry.Name))
        $files[$entry.Name] = @{ sha256 = $entry.Value; content = [Convert]::ToBase64String($bytes) }
    }
    $bundle = @{ revision = $Revision; version = $manifest.Version; files = $files } | ConvertTo-Json -Depth 6 -Compress
    if ($encoding.GetByteCount($bundle) -gt 1MB) { throw 'The distribution exceeds the client limit.' }
    [IO.File]::WriteAllText((Join-Path $package 'bundle.json'), $bundle, $encoding)
    $metadata = [ordered]@{
        version = $manifest.Version
        revision = $Revision
        manifestSha256 = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
        bootstrapSha256 = (Get-FileHash -LiteralPath $bootstrap -Algorithm SHA256).Hash.ToLowerInvariant()
        reports = $false
    }
    [IO.File]::WriteAllText((Join-Path $stage 'version.json'), ($metadata | ConvertTo-Json -Compress), $encoding)
    [IO.File]::WriteAllText((Join-Path $stage '_headers'), "/version.json" + [Environment]::NewLine +
        "  Cache-Control: no-store" + [Environment]::NewLine + "/rc2/*" + [Environment]::NewLine +
        "  Cache-Control: public, max-age=31536000, immutable" + [Environment]::NewLine +
        "  X-Content-Type-Options: nosniff" + [Environment]::NewLine, $encoding)
    [IO.Directory]::Move($stage, $destination)
    $metadata
} finally {
    if ([IO.Directory]::Exists($stage)) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
