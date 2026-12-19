#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$Revision,
    [Parameter(Mandatory)][string]$OutputPath
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root = Split-Path -Parent $PSScriptRoot
$manifestPath = Join-Path $root 'Catalog/release-files.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$manifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
$bootstrapHash = (Get-FileHash -LiteralPath (Join-Path $root 'Bootstrap.ps1') -Algorithm SHA256).Hash.ToLowerInvariant()
$memory = [IO.MemoryStream]::new()
$archive = [IO.Compression.ZipArchive]::new($memory, 'Create', $true)
try {
    foreach ($name in @('Bootstrap.ps1','Catalog/release-files.json') + @($manifest.Files.PSObject.Properties.Name)) {
        $source = Join-Path $root $name
        if ($name -notin 'Bootstrap.ps1','Catalog/release-files.json' -and
            (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ine $manifest.Files.PSObject.Properties[$name].Value) {
            throw "Run Tools/New-ReleaseManifest.ps1 before packing: $name"
        }
        $entry = $archive.CreateEntry($name,'Optimal')
        $entry.LastWriteTime = [DateTimeOffset]'2000-01-01T00:00:00Z'
        $stream = $entry.Open()
        try {
            $file = [IO.File]::OpenRead($source)
            try { $file.CopyTo($stream) } finally { $file.Dispose() }
        } finally { $stream.Dispose() }
    }
} finally { $archive.Dispose() }
$package = $memory.ToArray()
$memory.Dispose()
$sha = [Security.Cryptography.SHA256]::Create()
try { $packageHash = ([BitConverter]::ToString($sha.ComputeHash($package))).Replace('-','').ToLowerInvariant() }
finally { $sha.Dispose() }
$encoded = [Convert]::ToBase64String($package, [Base64FormattingOptions]::InsertLineBreaks) -replace '\r\n', "`n"
$template = @'
#requires -Version 5.1
[CmdletBinding()]
param([switch]$SelfTest,[string]$InstallRoot,[string]$StateRoot)
$ErrorActionPreference = 'Stop'
$revision = '__REVISION__'
$expectedBootstrap = '__BOOTSTRAP__'
$expectedManifest = '__MANIFEST__'
$expectedPackage = '__PACKAGEHASH__'
if (-not $InstallRoot) { $InstallRoot = Join-Path $env:LOCALAPPDATA 'YehorToolsForWin/OfflineVersions' }
$base = [IO.Path]::GetFullPath($InstallRoot)
$destination = Join-Path $base $revision

function Assert-OfflinePath([string]$Path) {
    for ($entry = $Path; $entry; $entry = Split-Path -Parent $entry) {
        $item = Get-Item -LiteralPath $entry -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Папка выпуска перенаправлена.' }
    }
}
function Assert-OfflineEntry([string]$Directory) {
    $bootstrap = Join-Path $Directory 'Bootstrap.ps1'
    $manifest = Join-Path $Directory 'Catalog/release-files.json'
    foreach ($path in @($bootstrap,$manifest)) { Assert-OfflinePath $path }
    if (-not [IO.File]::Exists($bootstrap) -or -not [IO.File]::Exists($manifest) -or
        (Get-FileHash -LiteralPath $bootstrap -Algorithm SHA256).Hash -ine $expectedBootstrap -or
        (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash -ine $expectedManifest) {
        throw 'Загрузчик или манифест в локальном выпуске не совпадает с контрольной суммой.'
    }
}
Assert-OfflinePath $destination
if (-not [IO.Directory]::Exists($destination)) {
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($base))
        if ($drive.DriveType -ne 'Fixed' -or -not $drive.IsReady -or $drive.AvailableFreeSpace -lt 16MB) {
            throw 'Укажите локальный диск со свободными 16 МиБ через -InstallRoot.'
        }
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $payload = [Convert]::FromBase64String(@"
__PAYLOAD__
"@)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = ([BitConverter]::ToString($sha.ComputeHash($payload))).Replace('-','') }
    finally { $sha.Dispose() }
    if ($digest -ine $expectedPackage) { throw 'Контрольная сумма встроенного пакета не совпадает.' }
    $staging = Join-Path $base ('.ytf-offline-' + [guid]::NewGuid().ToString('N'))
    $memory = [IO.MemoryStream]::new($payload)
    $archive = [IO.Compression.ZipArchive]::new($memory,'Read')
    try {
        foreach ($entry in $archive.Entries) {
            if ($entry.FullName -cnotmatch '^(?:[A-Za-z][A-Za-z0-9-]*/)?[A-Za-z][A-Za-z0-9.-]*\.(?:ps1|json)$') {
                throw 'Недопустимый путь внутри пакета.'
            }
            $target = Join-Path $staging $entry.FullName
            $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
            $inputStream = $entry.Open()
            try {
                $output = [IO.File]::Open($target,'CreateNew','Write','None')
                try { $inputStream.CopyTo($output) } finally { $output.Dispose() }
            } finally { $inputStream.Dispose() }
        }
        Assert-OfflineEntry $staging
        try { [IO.Directory]::Move($staging,$destination) }
        catch [IO.IOException] { if (-not [IO.Directory]::Exists($destination)) { throw } }
    } finally {
        $archive.Dispose()
        $memory.Dispose()
        if ([IO.Directory]::Exists($staging)) { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
Assert-OfflineEntry $destination
$command = @{ LocalRevision = $revision; ManifestSha256 = $expectedManifest; Wizard = (-not $SelfTest); SelfTest = $SelfTest }
if ($StateRoot) { $command.StateRoot = $StateRoot }
& (Join-Path $destination 'Bootstrap.ps1') @command
'@
$script = $template.Replace('__REVISION__',$Revision).Replace('__BOOTSTRAP__',$bootstrapHash).
    Replace('__MANIFEST__',$manifestHash).Replace('__PACKAGEHASH__',$packageHash).Replace('__PAYLOAD__',$encoded)
$output = [IO.Path]::GetFullPath($OutputPath)
[IO.File]::WriteAllText($output,($script -replace '\r\n',"`n") + "`n",[Text.UTF8Encoding]::new($true))
Get-FileHash -LiteralPath $output -Algorithm SHA256
