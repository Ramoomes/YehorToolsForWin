#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$manifestPath = Join-Path $root 'Catalog/release-files.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$manifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
$rev = '1234567890abcdef1234567890abcdef12345678'
$files = [ordered]@{}
foreach ($entry in $manifest.Files.PSObject.Properties) {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $root $entry.Name))
    $files[$entry.Name] = [pscustomobject]@{ content = [Convert]::ToBase64String($bytes); sha256 = $entry.Value }
}
$mock = @{
    Bundle = [pscustomobject]@{ revision = $rev; version = $manifest.Version; files = [pscustomobject]$files }
    ManifestRequests = 0; BundleRequests = 0; BrokenManifest = $false
}
$mockTransfer = {
    param($Uri,$Path,$Limit)
    if ($Uri -ceq "https://ytf.test/rc1/$rev/manifest.json" -and $Limit -eq 16KB) {
        $mock.ManifestRequests++
        if ($mock.BrokenManifest) { [IO.File]::WriteAllText($Path, '{}') }
        else { [IO.File]::Copy($manifestPath, $Path) }
        return
    }
    if ($Uri -ceq "https://ytf.test/rc1/$rev/bundle.json" -and $Limit -eq 1MB) {
        $mock.BundleRequests++
        [IO.File]::WriteAllText($Path, ($mock.Bundle | ConvertTo-Json -Depth 8 -Compress))
        return
    }
    throw 'Invalid request'
}.GetNewClosure()
$temp = Join-Path ([IO.Path]::GetTempPath()) ('ytf-bootstrap-' + [guid]::NewGuid().ToString('N'))
$loader = Join-Path $root 'Bootstrap.ps1'
try {
    $checks = 0
    function Check($State,[string]$Message) {
        if (-not $State) { throw $Message }
        $script:checks++
        "ok $script:checks - $Message"
    }
    $output = & $loader -SelfTest
    Check ($output.Count -eq 3 -and $output[0] -like 'Syntax: 15/15 PowerShell files*') 'local bootstrap parses all shipped PowerShell scripts and verifies both entry points'
    [void][IO.Directory]::CreateDirectory($temp)
    $tokens = $null
    $errors = $null
    $source = Get-Content -LiteralPath $loader -Raw -Encoding UTF8
    $ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
    $transport = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-YtfReleaseData' }, $true)
    $fixture = Join-Path $temp 'cold-bootstrap.ps1'
    $content = $source.Substring(0,$transport.Body.Extent.StartOffset) + '{ & $mockTransfer $Uri $Path $Limit }' +
        $source.Substring($transport.Body.Extent.EndOffset)
    [IO.File]::WriteAllText($fixture,$content,[Text.UTF8Encoding]::new($true))
    $directory = Join-Path $temp 'verified'
    $options = @{ SelfTest=$true; ExpectedRevision=$rev; ManifestSha256=$manifestHash; GatewayUri='https://ytf.test'; InstallRoot=$directory }
    $output = & $fixture @options
    Check ($output.Count -eq 3 -and $mock.ManifestRequests -eq 1 -and $mock.BundleRequests -eq 1 -and
        (Test-Path -LiteralPath (Join-Path $directory "$rev/Restore-YehorSetup.ps1"))) 'cold process authenticates manifest and installs its complete pinned bundle'
    $output = & $fixture @options
    Check ($output.Count -eq 3 -and $mock.ManifestRequests -eq 1 -and $mock.BundleRequests -eq 1) 'cached release starts without network'
    $file = Join-Path $directory "$rev/Setup/Engine.ps1"
    [IO.File]::WriteAllText($file,'bad cache')
    $rejected = $false
    try { & $fixture @options } catch { $rejected = $_.Exception.Message -like 'integrity-check-failed:*' }
    Check ($rejected -and $mock.BundleRequests -eq 1) 'modified installed payload is never executed'
    $mock.BrokenManifest = $true
    $options.InstallRoot = Join-Path $temp 'bad-manifest'
    $rejected = $false
    try { & $fixture @options } catch { $rejected = $_.Exception.Message -like 'Манифест не совпадает*' }
    Check ($rejected -and $mock.BundleRequests -eq 1 -and @(Get-ChildItem -LiteralPath $options.InstallRoot -Force).Count -eq 0) 'wrong manifest is refused before requesting the bundle'
    $mock.BrokenManifest = $false
    $mock.Bundle.files.'Setup/Engine.ps1'.content = 'YWJj'
    $options.InstallRoot = Join-Path $temp 'modified'
    $rejected = $false
    try { & $fixture @options } catch { $rejected = $_.Exception.Message -like 'integrity-check-failed:*' }
    Check ($rejected -and @(Get-ChildItem -LiteralPath $options.InstallRoot -Force).Count -eq 0) 'modified network payload is refused and staging is removed'
    $mock.Bundle.revision = 'f' * 40
    $options.InstallRoot = Join-Path $temp 'wrong-revision'
    $rejected = $false
    try { & $fixture @options } catch { $rejected = $_.Exception.Message -eq 'unexpected-release-revision' }
    Check ($rejected -and -not (Test-Path -LiteralPath (Join-Path $options.InstallRoot $rev))) 'unexpected revision is refused'
    $options.GatewayUri = 'http://ytf.test'
    $rejected = $false
    try { & $fixture @options } catch { $rejected = $true }
    Check ($rejected -and $mock.ManifestRequests -eq 4 -and $mock.BundleRequests -eq 3) 'plain HTTP is refused before network use'
    $command = & (Join-Path $root 'Tools/New-LaunchCommand.ps1') -Revision $rev -GatewayUri 'https://ytf.test'
    $null = [Management.Automation.Language.Parser]::ParseInput($command, [ref]$tokens, [ref]$errors)
    Check (-not $errors.Count -and $command -notmatch '[\r\n]' -and $command.Contains($manifestHash) -and
        $command.Contains((Get-FileHash -LiteralPath $loader -Algorithm SHA256).Hash)) 'one-line command parses and pins loader and manifest independently'
    # The local fixture has matching file hashes so only the syntax check can reject it.
    $syntaxFixture = Join-Path $temp 'syntax-fixture'
    $broken = @('Restore-YehorSetup.ps1','Setup/Wizard.ps1')
    $fixtureManifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($path in @('Bootstrap.ps1') + @($fixtureManifest.Files.PSObject.Properties.Name)) {
        $target = Join-Path $syntaxFixture $path
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
        if ($path -in $broken) {
            [IO.File]::WriteAllText($target, 'function {')
            $fixtureManifest.Files.PSObject.Properties[$path].Value = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
        } else {
            [IO.File]::Copy((Join-Path $root $path), $target)
        }
    }
    $fixtureManifest | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $syntaxFixture 'Catalog/release-files.json') -Encoding UTF8
    $beforeError = @()
    $rejected = $false
    try { & (Join-Path $syntaxFixture 'Bootstrap.ps1') -SelfTest | ForEach-Object { $beforeError += $_ } }
    catch { $rejected = $_.Exception.Message -like '*Restore-YehorSetup.ps1:*' -and $_.Exception.Message -like '*Setup/Wizard.ps1:*' }
    Check ($rejected -and -not $beforeError.Count) 'syntax check reports both files and stops before running either entry point'
    "Bootstrap: $checks checks passed"
} finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
