#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$manifest = Get-Content -LiteralPath (Join-Path $root 'Catalog/release-files.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$rev = '1234567890abcdef1234567890abcdef12345678'
$fakeFiles = [ordered]@{}
foreach ($entry in $manifest.Files.PSObject.Properties) {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $root $entry.Name))
    $fakeFiles[$entry.Name] = [pscustomobject]@{ content = [Convert]::ToBase64String($bytes); sha256 = $entry.Value }
}
$mock = @{ Bundle = [pscustomobject]@{ revision = $rev; version = $manifest.Version; files = [pscustomobject]$fakeFiles }; Requests = 0 }
$mockRequest = {
    param($Uri, $TimeoutSec, $MaximumRedirection)
    if ($Uri -cne 'https://ytf.test/bundle-alpha4' -or $MaximumRedirection -ne 0 -or $TimeoutSec -le 0) { throw 'invalid-HTTP-request' }
    $mock.Requests++
    return $mock.Bundle
}.GetNewClosure()
Set-Item -Path Function:Invoke-RestMethod -Value $mockRequest
$temp = Join-Path ([IO.Path]::GetTempPath()) ('ytf-bootstrap-' + [guid]::NewGuid().ToString('N'))
$loader = Join-Path $root 'Bootstrap.ps1'
try {
    $output = & $loader -SelfTest
    if ($output.Count -ne 2 -or $mock.Requests -ne 0) { throw 'Local bootstrap did not run both offline checks.' }
    Write-Output 'ok 1 - offline bootstrap uses trusted manifest'

    $directory = Join-Path $temp 'verified'
    $output = & $loader -SelfTest -ExpectedRevision $rev -GatewayUri 'https://ytf.test' -InstallRoot $directory
    if ($output.Count -ne 2 -or $mock.Requests -ne 1) { throw 'The release was not downloaded and checked once.' }
    if (-not (Test-Path -LiteralPath (Join-Path $directory "$rev/Restore-YehorSetup.ps1"))) { throw 'Missing recovery entry point.' }
    Write-Output 'ok 2 - pinned release and recovery are installed'

    $output = & $loader -SelfTest -ExpectedRevision $rev -GatewayUri 'https://ytf.test' -InstallRoot $directory
    if ($output.Count -ne 2 -or $mock.Requests -ne 1) { throw 'Installed version did not work offline.' }
    Write-Output 'ok 3 - verified installed version launches without network'

    $mock.Bundle.files.'Setup/Engine.ps1'.content = 'YWJj'
    $rejected = $false
    $broken = Join-Path $temp 'broken'
    try { & $loader -SelfTest -ExpectedRevision $rev -GatewayUri 'https://ytf.test' -InstallRoot $broken } catch { $rejected = $_.Exception.Message -like 'integrity-check-failed:*' }
    if (-not $rejected -or @(Get-ChildItem -LiteralPath $broken -Force).Count -ne 0) { throw 'Invalid bundle leaked into installed versions.' }
    Write-Output 'ok 4 - changed payload is rejected and staging removed'

    $mock.Bundle.revision = 'f' * 40
    $rejected = $false
    $wrongRevision = Join-Path $temp 'wrong-revision'
    try { & $loader -SelfTest -ExpectedRevision $rev -GatewayUri 'https://ytf.test' -InstallRoot $wrongRevision } catch { $rejected = $_.Exception.Message -eq 'unexpected-release-revision' }
    if (-not $rejected -or (Test-Path -LiteralPath $wrongRevision)) { throw 'Unexpected revision was accepted.' }
    Write-Output 'ok 5 - unexpected revision is rejected before installation'

    $rejected = $false
    try { & $loader -SelfTest -ExpectedRevision $rev -GatewayUri 'http://ytf.test' -InstallRoot (Join-Path $temp 'insecure') }
    catch { $rejected = $true }
    if (-not $rejected -or $mock.Requests -ne 3) { throw 'HTTP gateway was not rejected before network use.' }
    Write-Output 'ok 6 - explicitly configured staging must use HTTPS'
} finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
Write-Output 'Bootstrap: 6 checks passed'
