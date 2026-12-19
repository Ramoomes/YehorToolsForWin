#requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$SelfTest,
    [ValidatePattern('^[a-f0-9]{40}$')][string]$ExpectedRevision,
    [ValidatePattern('^[a-f0-9]{40}$')][string]$LocalRevision,
    [string]$StateRoot,
    [string]$InstallRoot,
    [uri]$GatewayUri = 'https://yehortools-gateway.ordo-bot.workers.dev'
)
$ErrorActionPreference = 'Stop'
if (-not $GatewayUri.IsAbsoluteUri -or $GatewayUri.Scheme -ne 'https' -or -not $GatewayUri.Host -or
    $GatewayUri.AbsolutePath -ne '/' -or $GatewayUri.UserInfo -or $GatewayUri.Query -or $GatewayUri.Fragment) {
    throw 'Адрес шлюза должен быть HTTPS-адресом без пути, параметров и учётных данных.'
}
$gateway = $GatewayUri.GetLeftPart([UriPartial]::Authority)
if ($ExpectedRevision -and $LocalRevision) { throw 'Укажите только один источник ревизии.' }
$manifestPath = Join-Path $PSScriptRoot 'Catalog/release-files.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$files = @(
    'Launcher.ps1', 'Catalog/apps.json', 'YehorSetup.ps1', 'Restore-YehorSetup.ps1',
    'Setup/Platform.ps1', 'Setup/Adapters.ps1', 'Setup/Engine.ps1', 'Setup/Catalog.ps1', 'Setup/Diagnostics.ps1',
    'Setup/Console.ps1', 'Setup/Reports.ps1', 'Setup/Startup.ps1', 'Setup/Maintenance.ps1', 'Setup/Wizard.ps1', 'Catalog/Applications.ps1'
)
if ($manifest.Version -ne '0.1.0-alpha.6' -or @($manifest.Files.PSObject.Properties).Count -ne $files.Count) {
    throw 'invalid-release-manifest'
}
foreach ($path in $files) {
    if ($manifest.Files.PSObject.Properties[$path].Value -notmatch '^[a-f0-9]{64}$') { throw "manifest-entry-missing: $path" }
}

function Assert-YtfBundle([string]$Directory) {
    foreach ($path in $files) {
        $file = Join-Path $Directory $path
        if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
            (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $manifest.Files.PSObject.Properties[$path].Value) {
            throw "integrity-check-failed: $path"
        }
    }
}
function Start-YtfRelease([string]$Directory) {
    Assert-YtfBundle $Directory
    $options = @{ SelfTest = $SelfTest; GatewayUri = $GatewayUri }
    if ($StateRoot) { $options.StateRoot = $StateRoot }
    if ($ExpectedRevision) { $options.Revision = $ExpectedRevision }
    if ($LocalRevision) { $options.Revision = $LocalRevision }
    & (Join-Path $Directory 'Launcher.ps1') @options
    if ($SelfTest) { & (Join-Path $Directory 'YehorSetup.ps1') -Mode SelfTest }
}

if (-not $ExpectedRevision) {
    if ($InstallRoot) { throw 'Для установки из сети укажите проверенную ревизию -ExpectedRevision.' }
    Start-YtfRelease $PSScriptRoot
    return
}
if (-not $InstallRoot) { $InstallRoot = Join-Path $env:LOCALAPPDATA 'YehorToolsForWin/Versions' }
$base = [IO.Path]::GetFullPath($InstallRoot)
$destination = Join-Path $base $ExpectedRevision
if (Test-Path -LiteralPath $destination) {
    Start-YtfRelease $destination
    return
}

$previousTls = [Net.ServicePointManager]::SecurityProtocol
$staging = $null
try {
    [Net.ServicePointManager]::SecurityProtocol = $previousTls -bor [Net.SecurityProtocolType]::Tls12
    Write-Host "Загрузка YehorToolsForWin $ExpectedRevision..."
    $bundle = Invoke-RestMethod -Uri "$gateway/bundle-alpha6" -TimeoutSec 30 -MaximumRedirection 0
    if ($bundle.revision -cne $ExpectedRevision -or $bundle.version -cne $manifest.Version) { throw 'unexpected-release-revision' }
    $null = [IO.Directory]::CreateDirectory($base)
    $staging = Join-Path $base ('.staging-' + [guid]::NewGuid().ToString('N'))
    foreach ($path in $files) {
        $item = $bundle.files.PSObject.Properties[$path].Value
        $trusted = $manifest.Files.PSObject.Properties[$path].Value
        if (-not $item -or $item.sha256 -ne $trusted -or $item.content.Length -gt 180000) { throw "unexpected-file: $path" }
        $target = Join-Path $staging $path
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
        [IO.File]::WriteAllBytes($target, [Convert]::FromBase64String($item.content))
    }
    Assert-YtfBundle $staging
    try { [IO.Directory]::Move($staging, $destination) }
    catch [IO.IOException] {
        if (-not (Test-Path -LiteralPath $destination -PathType Container)) { throw }
        Assert-YtfBundle $destination
    }
    Start-YtfRelease $destination
} finally {
    [Net.ServicePointManager]::SecurityProtocol = $previousTls
    if ($staging -and (Test-Path -LiteralPath $staging)) {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
}
