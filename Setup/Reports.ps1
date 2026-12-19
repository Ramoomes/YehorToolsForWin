function Save-YtfRun([string]$State, $Platform, $Before, $After, [object[]]$Operations, [string]$Revision) {
    $null = [IO.Directory]::CreateDirectory($State)
    $id = [guid]::NewGuid().ToString()
    $report = [pscustomobject]@{
        Id = $id
        Schema = 1
        Revision = $Revision
        CreatedUtc = [DateTime]::UtcNow.ToString('o')
        Platform = $Platform
        Operations = $Operations
        Metrics = Compare-YtfMetrics $Before $After
        Method = 'Короткие замеры в одном сеансе. Без контроля нагрузки и повторных замеров после входа причинный прирост не определён.'
        ExpectedEffects = @(
            foreach ($result in $Operations) {
                if ($result.Status -eq 'applied') {
                    (Get-YtfRules | Where-Object Id -eq $result.Id).Benefit
                }
            }
        )
    }
    $path = Join-Path $State "result-$id.json"
    Save-YtfJson $path $report
    Write-Host "Отчёт: $path"
    return $report
}

function ConvertTo-YtfReportEnvelope($Report) {
    if ($null -eq $Report -or $Report.Id -notmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' -or
        $Report.Revision -notmatch '^[a-f0-9]{40}$' -or $Report.Revision -eq ('0' * 40) -or
        $Report.Platform.Architecture -notin @('x86', 'x64') -or $Report.Platform.Build -ne 19045 -or
        $Report.Operations.Count -lt 1 -or $Report.Operations.Count -gt 4) { throw 'Неподдерживаемый формат отчёта.' }
    $ids = @((Get-YtfRules).Id)
    $codes = @{
        applied = @('verified')
        skipped = @('ineligible', 'read-failed', 'changed-since-preview', 'already-set')
        interrupted = @('recover-before-retry')
    }
    $ops = @(
        foreach ($item in $Report.Operations) {
            if ($item.Id -notin $ids -or $item.Status -isnot [string] -or
                -not $codes.ContainsKey($item.Status) -or $item.Code -notin $codes[$item.Status]) {
                throw 'Отчёт содержит неизвестную операцию.'
            }
            [ordered]@{ id = $item.Id; status = $item.Status; code = $item.Code }
        }
    )
    return [ordered]@{
        consent = $true
        id = $Report.Id
        revision = $Report.Revision
        version = '0.1.0-alpha.3'
        arch = $Report.Platform.Architecture
        build = [int]$Report.Platform.Build
        operations = $ops
    }
}
