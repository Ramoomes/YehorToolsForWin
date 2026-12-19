function Test-YtfAppPath([string]$Path, [switch]$Wildcard) {
    if (-not $Path -or [IO.Path]::IsPathRooted($Path) -or $Path -match '[:<>"?|\x00-\x1f]' -or
        ($Path.Contains('*') -and -not $Wildcard)) { return $false }
    foreach ($part in $Path -split '[/\\]') {
        if (-not $part -or $part -in '.', '..' -or $part -match '[. ]$|^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') { return $false }
    }
    return $true
}

function Test-YtfAppUri([uri]$Uri) {
    return ($Uri.IsAbsoluteUri -and $Uri.Scheme -eq 'https' -and $Uri.Host -and -not $Uri.UserInfo -and -not $Uri.Fragment)
}

function Read-YtfAppCatalog([string]$Path) {
    $apps = @(Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
    $seen = @{}
    foreach ($app in $apps) {
        if ($app.id -notmatch '^[a-z0-9-]+$' -or $seen.ContainsKey($app.id) -or $app.kind -notin 'zip','msi' -or
            -not $app.family -or -not $app.category -or -not $app.version -or -not $app.license -or
            -not $app.requirements -or -not (Test-YtfAppUri $app.source)) { throw 'invalid-application' }
        $seen[$app.id] = $true
        if ($app.kind -eq 'msi' -and $app.msi -notin '7zip','default') { throw 'invalid-msi-method' }
        foreach ($arch in 'x86','x64') {
            $asset = $app.variants.$arch
            if (-not (Test-YtfAppUri $asset.url) -or $asset.sha256 -notmatch '^[a-f0-9]{64}$' -or
                [long]$asset.bytes -lt 1 -or [long]$asset.bytes -gt 600MB -or
                -not (Test-YtfAppPath $asset.exe -Wildcard:($app.id -eq 'sumatra'))) { throw 'invalid-application-asset' }
        }
        foreach ($relative in $app.detect) {
            if (-not (Test-YtfAppPath $relative)) { throw 'invalid-application-detection' }
        }
    }
    if (-not $apps.Count) { throw 'empty-application-catalog' }
    $apps
}

function Find-YtfAppExecutable([string]$Directory, [string]$Relative, [switch]$Wildcard) {
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { return }
    $path = $Directory
    $parts = @($Relative -split '[/\\]')
    for ($i = 0; $i -lt $parts.Count - 1; $i++) {
        $part = $parts[$i]
        $path = Join-Path $path $part
        $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if (-not $item -or -not $item.PSIsContainer -or $item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
    }
    $rootItem = Get-Item -LiteralPath $Directory -ErrorAction SilentlyContinue
    if (-not $rootItem -or $rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
    $fileName = $parts[-1]
    if ($Wildcard) {
        $matches = @(Get-ChildItem -LiteralPath $path -Filter $fileName -File -ErrorAction SilentlyContinue)
        if ($matches.Count -ne 1) { return }
        $file = $matches[0]
    } else {
        $file = Get-Item -LiteralPath (Join-Path $path $fileName) -ErrorAction SilentlyContinue
    }
    if ($file -and -not $file.PSIsContainer -and -not ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $file.FullName }
}

function Find-YtfApplication($App, [string]$LibraryRoot, [string]$Architecture) {
    $variant = $App.variants.$Architecture
    if (-not $variant) { return }
    $local = Find-YtfAppExecutable (Join-Path $LibraryRoot $App.id) $variant.exe -Wildcard:($App.id -eq 'sumatra')
    if ($local) { return $local }
    $bases = @($env:ProgramW6432, $env:ProgramFiles, [Environment]::GetEnvironmentVariable('ProgramFiles(x86)'), $env:LOCALAPPDATA) |
        Where-Object { $_ -and [IO.Path]::IsPathRooted($_) } | Select-Object -Unique
    foreach ($base in $bases) {
        foreach ($relative in $App.detect) {
            $file = Find-YtfAppExecutable $base $relative
            if ($file) { return $file }
        }
    }
}

function Get-YtfApplicationPlan($Catalog, [string]$LibraryRoot, $Platform, [string]$Preset, [string]$Purpose) {
    foreach ($app in $Catalog) {
        $asset = $app.variants.($Platform.Architecture)
        $path = if ($asset) { Find-YtfApplication $app $LibraryRoot $Platform.Architecture }
        $status = if (-not $asset -or -not $Platform.Supported -or $Platform.Build -lt $app.minBuild) { 'unsupported' }
            elseif ($path) { 'installed' }
            elseif ($app.kind -eq 'msi' -and -not $Platform.IsAdmin) { 'requires-admin' }
            else { 'ready' }
        $matchesPurpose = $Purpose -in $app.purposes -or 'Any' -in $app.purposes
        $recommended = $status -eq 'ready' -and $matchesPurpose -and ($Preset -ne 'Legacy' -or $app.legacy)
        [pscustomobject]@{ App = $app; Status = $status; Path = $path; Asset = $asset; Recommended = $recommended }
    }
}

function Get-YtfPackage([uri]$Uri, [string]$Path, [long]$Bytes) {
    Add-Type -AssemblyName System.Net.Http
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $client.DefaultRequestHeaders.UserAgent.ParseAdd('YehorToolsForWin/0.1.0-alpha.6')
    $timer = [Threading.CancellationTokenSource]::new([TimeSpan]::FromMinutes(8))
    try {
        for ($redirect = 0; $redirect -le 5; $redirect++) {
            if (-not (Test-YtfAppUri $Uri)) { throw 'unsafe-redirect' }
            $response = $client.GetAsync($Uri, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $timer.Token).GetAwaiter().GetResult()
            try {
                $code = [int]$response.StatusCode
                if ($code -in 301,302,303,307,308 -and $response.Headers.Location -and $redirect -lt 5) {
                    $Uri = [uri]::new($Uri, $response.Headers.Location)
                    continue
                }
                if ($code -ne 200 -or ($null -ne $response.Content.Headers.ContentLength -and $response.Content.Headers.ContentLength -ne $Bytes)) {
                    throw 'unexpected-download-response'
                }
                $inputStream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                $outputStream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                try {
                    $buffer = [byte[]]::new(65536)
                    $total = 0L
                    while (($count = $inputStream.ReadAsync($buffer, 0, $buffer.Length, $timer.Token).GetAwaiter().GetResult()) -gt 0) {
                        $total += $count
                        if ($total -gt $Bytes) { throw 'download-limit' }
                        $outputStream.Write($buffer, 0, $count)
                    }
                    if ($total -ne $Bytes) { throw 'incomplete-download' }
                } finally { $outputStream.Dispose(); $inputStream.Dispose() }
                return
            } finally { $response.Dispose() }
        }
        throw 'redirect-limit'
    } finally { $client.Dispose(); $timer.Dispose() }
}

function Expand-YtfPackage([string]$Path, [string]$Staging) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        if ($archive.Entries.Count -gt 12000) { throw 'archive-entry-limit' }
        $total = 0L
        $seen = @{}
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName.TrimEnd('/', '\')
            if (-not (Test-YtfAppPath $name) -or $seen.ContainsKey(($name -replace '\\','/')) -or
                (($entry.ExternalAttributes -shr 16) -band 0xF000) -eq 0xA000 -or
                ($entry.ExternalAttributes -band 0x400)) { throw 'unsafe-archive-entry' }
            $seen[($name -replace '\\','/')] = $true
            $total += $entry.Length
            if ($total -gt 2GB) { throw 'archive-size-limit' }
        }
        [IO.Compression.ZipFile]::ExtractToDirectory($Path, $Staging)
    } finally { $archive.Dispose() }
}

function New-YtfAppResult($App, [string]$Status, [string]$Code) {
    [pscustomobject]@{ Id = $App.id; Status = $Status; Code = $Code }
}

function Install-YtfApplication($App, [string]$LibraryRoot, $Platform) {
    $asset = $App.variants.($Platform.Architecture)
    if (-not $Platform.Supported -or -not $asset -or $Platform.Build -lt $App.minBuild) { return (New-YtfAppResult $App 'skipped' 'unsupported') }
    if (Find-YtfApplication $App $LibraryRoot $Platform.Architecture) { return (New-YtfAppResult $App 'skipped' 'already-present') }
    if ($App.kind -eq 'msi' -and -not $Platform.IsAdmin) { return (New-YtfAppResult $App 'skipped' 'requires-admin') }
    $folder = Join-Path $LibraryRoot $App.id
    $lock = $null
    $work = $null
    $verified = $null
    $stage = 'prepare'
    try {
        [void][IO.Directory]::CreateDirectory($LibraryRoot)
        if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and -not (Test-YtfDirectoryChain $LibraryRoot)) {
            throw 'unsafe-library-location'
        }
        $lock = [IO.File]::Open((Join-Path $LibraryRoot ('.' + $App.id + '.lock')), 'OpenOrCreate', 'ReadWrite', 'None')
        if (Find-YtfApplication $App $LibraryRoot $Platform.Architecture) { return (New-YtfAppResult $App 'skipped' 'already-present') }
        if (Test-Path -LiteralPath $folder) { return (New-YtfAppResult $App 'skipped' 'folder-exists') }
        $work = Join-Path $LibraryRoot ('.ytf-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($work)
        $package = Join-Path $work ('package.' + $App.kind)
        $stage = 'download'
        Write-Host "Загрузка $($App.name), $([Math]::Round($asset.bytes / 1MB, 1)) МиБ..."
        Get-YtfPackage $asset.url $package $asset.bytes
        $stage = 'hash'
        $verified = [IO.File]::Open($package, 'Open', 'Read', 'Read')
        if ((Get-FileHash -InputStream $verified -Algorithm SHA256).Hash -ne $asset.sha256) { throw 'package-hash-mismatch' }
        $stage = 'install'
        $code = 'verified-path'
        if ($App.kind -eq 'zip') {
            $staging = Join-Path $work 'unpacked'
            Expand-YtfPackage $package $staging
            if (-not (Find-YtfAppExecutable $staging $asset.exe -Wildcard:($App.id -eq 'sumatra'))) { throw 'unexpected-archive-layout' }
            [IO.Directory]::Move($staging, $folder)
        } else {
            if ($package -match '["\x00-\x1f]') { throw 'unsafe-msi-path' }
            $arguments = '/i "' + $package + '" /passive /norestart'
            if ($App.msi -eq '7zip') { $arguments += ' INSTALLDIR="' + $folder + '"' }
            $process = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32/msiexec.exe') -ArgumentList $arguments -Wait -PassThru
            if ($process.ExitCode -notin 0,3010) { return (New-YtfAppResult $App 'error' ('msi-' + $process.ExitCode)) }
            if ($process.ExitCode -eq 3010) { $code = 'restart-required' }
        }
        $stage = 'verify'
        if (-not (Find-YtfApplication $App $LibraryRoot $Platform.Architecture)) { throw 'executable-not-found' }
        return (New-YtfAppResult $App 'ok' $code)
    } catch {
        Write-Verbose $_.Exception.Message
        return (New-YtfAppResult $App 'error' ($stage + '-failed'))
    } finally {
        if ($verified) { $verified.Dispose() }
        if ($work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
        if ($lock) { $lock.Dispose() }
    }
}
