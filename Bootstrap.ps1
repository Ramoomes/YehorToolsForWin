#requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$SelfTest,
    [switch]$Wizard,
    [ValidatePattern('^[a-f0-9]{64}$')][string]$ManifestSha256,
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
$files = @(
    'Launcher.ps1', 'Catalog/apps.json', 'YehorSetup.ps1', 'Restore-YehorSetup.ps1',
    'Setup/Platform.ps1', 'Setup/Adapters.ps1', 'Setup/Engine.ps1', 'Setup/Catalog.ps1', 'Setup/Diagnostics.ps1',
    'Setup/Console.ps1', 'Setup/Reports.ps1', 'Setup/Startup.ps1', 'Setup/Maintenance.ps1', 'Setup/Wizard.ps1', 'Catalog/Applications.ps1'
)
$releaseVersion = '0.1.0-rc.1'

function Assert-YtfInstallPath([string]$Path) {
    for ($entry = $Path; $entry; $entry = Split-Path -Parent $entry) {
        $item = Get-Item -LiteralPath $entry -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Папка установки содержит перенаправление.' }
    }
}
function Get-YtfReleaseStorage {
    if ($InstallRoot) { return [IO.Path]::GetFullPath($InstallRoot) }
    $default = Join-Path $env:LOCALAPPDATA 'YehorToolsForWin/Versions'
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return $default }
    $disk = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($default))
    if ($disk.DriveType -eq 'Fixed' -and [IO.Directory]::Exists((Join-Path $default $ExpectedRevision))) { return $default }
    if ($disk.DriveType -eq 'Fixed' -and $disk.IsReady -and $disk.AvailableFreeSpace -ge 16MB) { return $default }
    throw 'Для загрузки нужно 16 МиБ на локальном диске. Укажите папку другого диска параметром -InstallRoot.'
}
function Get-YtfReleaseData([string]$Uri, [string]$Path, [int]$Limit) {
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $response = $null
        $output = $null
        $success = $false
        $request = [Net.HttpWebRequest][Net.WebRequest]::Create($Uri)
        $request.AllowAutoRedirect = $false
        $request.Timeout = 15000
        $request.ReadWriteTimeout = 15000
        try {
            $response = $request.GetResponse()
            if ([int]$response.StatusCode -ne 200 -or $response.ContentLength -gt $Limit) { throw 'release-response-invalid' }
            $inputStream = $response.GetResponseStream()
            $output = [IO.File]::Open($Path, 'CreateNew', 'Write', 'None')
            $buffer = [byte[]]::new(32768)
            $total = 0
            while (($count = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $total += $count
                if ($total -gt $Limit) { throw 'release-response-too-large' }
                $output.Write($buffer, 0, $count)
            }
            if ($total -eq 0 -or ($response.ContentLength -ge 0 -and $total -ne $response.ContentLength)) { throw 'release-response-incomplete' }
            $success = $true
            return
        } catch [Net.WebException] {
            $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            if ($_.Exception.Response) { $_.Exception.Response.Dispose() }
            if ($attempt -eq 3 -or ($code -ne 0 -and $code -notin 408,429,500,502,503,504)) {
                throw "Не удалось загрузить выпуск. Код ответа: $code. Проверьте адрес шлюза и соединение."
            }
        } finally {
            if ($output) { $output.Dispose() }
            if ($response) { $response.Dispose() }
            if ($output -and -not $success) { [IO.File]::Delete($Path) }
        }
        Start-Sleep -Seconds ($attempt * 2)
    }
}
function Read-YtfReleaseManifest([string]$Path) {
    Assert-YtfInstallPath $Path
    if (-not [IO.File]::Exists($Path) -or (Get-Item -LiteralPath $Path).Length -gt 16KB) { throw 'Манифест отсутствует или слишком велик.' }
    if ($ManifestSha256 -and (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $ManifestSha256) {
        throw 'Манифест не совпадает с контрольной суммой из команды запуска.'
    }
    $data = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($data.Version -cne $releaseVersion -or @($data.Files.PSObject.Properties).Count -ne $files.Count) { throw 'invalid-release-manifest' }
    foreach ($path in $files) {
        if ($data.Files.PSObject.Properties[$path].Value -notmatch '^[a-f0-9]{64}$') { throw "manifest-entry-missing: $path" }
    }
    return $data
}
function Assert-YtfBundle([string]$Directory) {
    foreach ($path in $files) {
        $file = Join-Path $Directory $path
        Assert-YtfInstallPath $file
        if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
            (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $manifest.Files.PSObject.Properties[$path].Value) {
            throw "integrity-check-failed: $path"
        }
    }
}
function Start-YtfRelease([string]$Directory) {
    Assert-YtfBundle $Directory
    if ($SelfTest) {
        $scripts = @('Bootstrap.ps1') + @($files -like '*.ps1')
        $failures = @(foreach ($path in $scripts) {
            # A network bundle carries only the manifest payload, not the already-running bootstrap.
            $scriptFile = if ($path -eq 'Bootstrap.ps1') { $PSCommandPath } else { Join-Path $Directory $path }
            $tokens = $null
            $parseErrors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile($scriptFile, [ref]$tokens, [ref]$parseErrors)
            foreach ($parseError in $parseErrors) {
                '{0}:{1}:{2}: {3}' -f $path, $parseError.Extent.StartLineNumber, $parseError.Extent.StartColumnNumber, $parseError.Message
            }
        })
        if ($failures.Count) { throw ("PowerShell syntax check failed:" + [Environment]::NewLine + ($failures -join [Environment]::NewLine)) }
        Write-Output "Syntax: $($scripts.Count)/$($scripts.Count) PowerShell files (PowerShell $($PSVersionTable.PSVersion))"
    }
    $options = @{ SelfTest = $SelfTest; Wizard = $Wizard; GatewayUri = $GatewayUri }
    if ($StateRoot) { $options.StateRoot = $StateRoot }
    if ($ExpectedRevision) { $options.Revision = $ExpectedRevision }
    if ($LocalRevision) { $options.Revision = $LocalRevision }
    & (Join-Path $Directory 'Launcher.ps1') @options
    if ($SelfTest) { & (Join-Path $Directory 'YehorSetup.ps1') -Mode SelfTest }
}

$localManifest = Join-Path $PSScriptRoot 'Catalog/release-files.json'
if (-not $ExpectedRevision) {
    if ($InstallRoot) { throw 'Для установки из сети укажите проверенную ревизию -ExpectedRevision.' }
    $manifest = Read-YtfReleaseManifest $localManifest
    Start-YtfRelease $PSScriptRoot
    return
}
if (-not $ManifestSha256 -and -not [IO.File]::Exists($localManifest)) { throw 'Для сетевого запуска требуется SHA-256 доверенного манифеста.' }
$base = Get-YtfReleaseStorage
$destination = Join-Path $base $ExpectedRevision
Assert-YtfInstallPath $destination
$cachedManifest = Join-Path $destination 'Catalog/release-files.json'
if (Test-Path -LiteralPath $destination) {
    $manifest = if ($ManifestSha256) { Read-YtfReleaseManifest $cachedManifest } else { Read-YtfReleaseManifest $localManifest }
    Start-YtfRelease $destination
    return
}
if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
    $disk = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($base))
    if ($disk.DriveType -ne 'Fixed' -or -not $disk.IsReady -or $disk.AvailableFreeSpace -lt 16MB) {
        throw 'Выберите локальный диск со свободными 16 МиБ через -InstallRoot.'
    }
}

$previousTls = [Net.ServicePointManager]::SecurityProtocol
$staging = $null
try {
    [Net.ServicePointManager]::SecurityProtocol = $previousTls -bor [Net.SecurityProtocolType]::Tls12
    Write-Host "Загрузка YehorToolsForWin $ExpectedRevision..."
    $null = [IO.Directory]::CreateDirectory($base)
    $staging = Join-Path $base ('.staging-' + [guid]::NewGuid().ToString('N'))
    $manifestPath = Join-Path $staging 'Catalog/release-files.json'
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $manifestPath))
    if ([IO.File]::Exists($localManifest)) { [IO.File]::Copy($localManifest, $manifestPath) }
    else { Get-YtfReleaseData "$gateway/rc1/$ExpectedRevision/manifest.json" $manifestPath 16KB }
    $manifest = Read-YtfReleaseManifest $manifestPath
    $transfer = Join-Path $staging 'bundle.download'
    Get-YtfReleaseData "$gateway/rc1/$ExpectedRevision/bundle.json" $transfer 1MB
    $bundle = Get-Content -LiteralPath $transfer -Raw -Encoding UTF8 | ConvertFrom-Json
    [IO.File]::Delete($transfer)
    if ($bundle.revision -cne $ExpectedRevision -or $bundle.version -cne $manifest.Version -or
        @($bundle.files.PSObject.Properties).Count -ne $files.Count) { throw 'unexpected-release-revision' }
    foreach ($path in $files) {
        $item = $bundle.files.PSObject.Properties[$path].Value
        $trusted = $manifest.Files.PSObject.Properties[$path].Value
        if (-not $item -or $item.sha256 -cne $trusted -or $item.content -isnot [string] -or $item.content.Length -gt 180000) { throw "unexpected-file: $path" }
        $target = Join-Path $staging $path
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
        [IO.File]::WriteAllBytes($target, [Convert]::FromBase64String($item.content))
    }
    Assert-YtfBundle $staging
    try { [IO.Directory]::Move($staging, $destination) }
    catch [IO.IOException] {
        if (-not (Test-Path -LiteralPath $destination -PathType Container)) { throw }
        if ($ManifestSha256) { $manifest = Read-YtfReleaseManifest $cachedManifest }
    }
    Start-YtfRelease $destination
} finally {
    [Net.ServicePointManager]::SecurityProtocol = $previousTls
    if ($staging -and (Test-Path -LiteralPath $staging)) {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
}
