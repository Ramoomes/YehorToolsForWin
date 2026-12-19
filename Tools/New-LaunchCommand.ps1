#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$Revision,
    [Parameter(Mandatory)][uri]$GatewayUri,
    [switch]$SelfTest
)
$ErrorActionPreference = 'Stop'
if (-not $GatewayUri.IsAbsoluteUri -or $GatewayUri.Scheme -ne 'https' -or $GatewayUri.UserInfo -or
    $GatewayUri.Query -or $GatewayUri.Fragment -or $GatewayUri.AbsolutePath -ne '/') { throw 'Specify an HTTPS origin.' }
$root = Split-Path -Parent $PSScriptRoot
$gateway = $GatewayUri.GetLeftPart([UriPartial]::Authority)
$bootstrap = (Get-FileHash -LiteralPath (Join-Path $root 'Bootstrap.ps1') -Algorithm SHA256).Hash
$manifest = (Get-FileHash -LiteralPath (Join-Path $root 'Catalog/release-files.json') -Algorithm SHA256).Hash
$template = @'
& {
    $ErrorActionPreference='Stop'
    $r='__REVISION__'
    $g='__GATEWAY__'
    $h='__BOOTSTRAP__'
    $p=Join-Path $env:LOCALAPPDATA ('YTF-'+$r+'.ps1')
    if (!(Test-Path -LiteralPath $p)) {
        $t=$p+'.'+[guid]::NewGuid().ToString('N')+'.part'
        $tls=[Net.ServicePointManager]::SecurityProtocol
        try {
            [Net.ServicePointManager]::SecurityProtocol=$tls -bor [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest "$g/rc1/$r/bootstrap.ps1" -UseBasicParsing -MaximumRedirection 0 -TimeoutSec 30 -OutFile $t
            if ((Get-Item -LiteralPath $t).Length -gt 32768 -or (Get-FileHash -LiteralPath $t).Hash -ine $h) { throw 'Bootstrap SHA-256 mismatch' }
            if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { Unblock-File -LiteralPath $t }
            try { [IO.File]::Move($t,$p) } catch [IO.IOException] { if (!(Test-Path -LiteralPath $p -PathType Leaf)) { throw } }
        } finally {
            [Net.ServicePointManager]::SecurityProtocol=$tls
            if ([IO.File]::Exists($t)) { [IO.File]::Delete($t) }
        }
    }
    $f=Get-Item -LiteralPath $p -Force
    if ($f.PSIsContainer -or ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $f.Length -gt 32768 -or (Get-FileHash -LiteralPath $p).Hash -ine $h) { throw 'Cached bootstrap SHA-256 mismatch' }
    & $p -ExpectedRevision $r -ManifestSha256 '__MANIFEST__' -GatewayUri $g __MODE__
}
'@
$command = $template.Replace('__REVISION__',$Revision).Replace('__GATEWAY__',$gateway).
    Replace('__BOOTSTRAP__',$bootstrap).Replace('__MANIFEST__',$manifest).Replace('__MODE__', $(if ($SelfTest) { '-SelfTest' } else { '-Wizard' }))
# Preserve the continuation of multi-line expressions when serializing the block.
(($command -replace '\r?\n\s*\$f\.Length',' $f.Length') -replace '\r?\n\s*(?=\}|catch|finally)',' ' -replace '\r?\n\s*','; ') -replace '\{\s*;','{ '
