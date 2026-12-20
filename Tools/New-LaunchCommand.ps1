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
$source = Join-Path $root 'Bootstrap.ps1'
$bootstrap = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
$manifest = (Get-FileHash -LiteralPath (Join-Path $root 'Catalog/release-files.json') -Algorithm SHA256).Hash
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
if ($errors) { throw ($errors -join [Environment]::NewLine) }
$helpers = @(
    foreach ($name in 'Assert-YtfInstallPath','Get-YtfReleaseStorage','Get-YtfReleaseData') {
        $node = $ast.Find({ param($item) $item -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $item.Name -eq $name }, $true)
        if (-not $node) { throw "Missing bootstrap function $name" }
        $node.Extent.Text
    }
) -join [Environment]::NewLine
$template = @'
& {
    $ErrorActionPreference = 'Stop'
    $revision = '__REVISION__'
    $gateway = '__GATEWAY__'
    $hash = '__BOOTSTRAP__'
    __HELPERS__
    $windows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    if (-not $windows -and '__MODE__' -ne '-SelfTest') { throw 'Windows 10 22H2 x64 or x86 is required.' }
    if ($windows -and '__MODE__' -ne '-SelfTest') {
        $os = Get-CimInstance Win32_OperatingSystem -Property BuildNumber,ProductType -OperationTimeoutSec 8 -ErrorAction Stop
        $cpu = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
        if ($os.BuildNumber -ne '19045' -or $os.ProductType -ne 1 -or $cpu -notin 'AMD64','x86') { throw 'Windows 10 22H2 x64 or x86 is required.' }
    }
    $root = Get-YtfReleaseStorage $revision
    Assert-YtfInstallPath $root
    [void][IO.Directory]::CreateDirectory($root)
    $file = Join-Path $root ("launcher-$revision.ps1")
    Assert-YtfInstallPath $file
    if (-not (Test-Path -LiteralPath $file)) {
        $part = $file + '.' + [guid]::NewGuid().ToString('N') + '.part'
        $tls = [Net.ServicePointManager]::SecurityProtocol
        try {
            [Net.ServicePointManager]::SecurityProtocol = $tls -bor [Net.SecurityProtocolType]::Tls12
            Get-YtfReleaseData "$gateway/rc2/$revision/bootstrap.ps1" $part 32768
            if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ine $hash) { throw 'Неверная контрольная сумма загрузчика.' }
            if ($windows) { Unblock-File -LiteralPath $part -ErrorAction Stop }
            try { [IO.File]::Move($part,$file) }
            catch [IO.IOException] { if (-not [IO.File]::Exists($file)) { throw } }
        } finally {
            [Net.ServicePointManager]::SecurityProtocol = $tls
            if ([IO.File]::Exists($part)) { [IO.File]::Delete($part) }
        }
    }
    Assert-YtfInstallPath $file
    if (-not [IO.File]::Exists($file) -or (Get-Item -LiteralPath $file).Length -gt 32768 -or
        (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ine $hash) { throw 'Неверная контрольная сумма сохранённого загрузчика.' }
    $arguments = @('-ExpectedRevision', $revision, '-ManifestSha256', '__MANIFEST__', '-GatewayUri', $gateway, '-InstallRoot', $root, '__MODE__')
    if ($windows) {
        & (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe') -NoProfile -ExecutionPolicy RemoteSigned -File $file @arguments
        if ($LASTEXITCODE) { throw "YehorToolsForWin: $LASTEXITCODE" }
    } else {
        $options = @{
            ExpectedRevision = $revision; ManifestSha256 = '__MANIFEST__'; GatewayUri = $gateway; InstallRoot = $root
            SelfTest = ('__MODE__' -eq '-SelfTest')
        }
        & $file @options
    }
}
'@
$template.Replace('__REVISION__',$Revision).Replace('__GATEWAY__',$gateway).Replace('__BOOTSTRAP__',$bootstrap).
    Replace('__MANIFEST__',$manifest).Replace('__HELPERS__',$helpers).Replace('__MODE__', $(if ($SelfTest) { '-SelfTest' } else { '-Wizard' }))
