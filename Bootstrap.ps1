#requires -Version 5.1
param([switch]$SelfTest)

$ErrorActionPreference = 'Stop'
$gateway = 'https://yehortools-gateway.ordo-bot.workers.dev'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
Write-Host 'Загрузка опубликованной версии YehorToolsForWin...'
$bundle = Invoke-RestMethod -Uri "$gateway/bundle" -TimeoutSec 30
if ($bundle.revision -notmatch '^[a-f0-9]{40}$') { throw 'Invalid release revision' }
$dir = Join-Path $env:LOCALAPPDATA ('YehorToolsForWin\Runtime\' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path (Join-Path $dir 'Catalog') -Force | Out-Null
try {
    foreach ($path in @('Launcher.ps1','Catalog/apps.json')) {
        $item = $bundle.files.PSObject.Properties[$path].Value
        if (-not $item -or $item.sha256 -notmatch '^[a-f0-9]{64}$') { throw 'Missing file or hash' }
        $bytes = [Convert]::FromBase64String($item.content)
        $target = Join-Path $dir $path
        [IO.File]::WriteAllBytes($target,$bytes)
        if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $item.sha256) { throw 'Release integrity check failed' }
    }
    Write-Host "Ревизия: $($bundle.revision)"
    & (Join-Path $dir 'Launcher.ps1') -Revision $bundle.revision -SelfTest:$SelfTest
} finally {
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
}
