param(
    [string]$OutJson = "",
    [switch]$IncludeCommandLine
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..\..")).Path
$dbPath = Join-Path $projectRoot "knowledge\process_db.json"
. (Join-Path $projectRoot "src\Classifier.ps1")

if ([string]::IsNullOrWhiteSpace($OutJson)) {
    $reportsDir = Join-Path $projectRoot "reports"
    if (-not (Test-Path -LiteralPath $reportsDir)) {
        New-Item -ItemType Directory -Path $reportsDir -Force | Out-Null
    }
    $OutJson = Join-Path $reportsDir "collected_processes.json"
}

$results = Invoke-ProcessSecurityScan -DbPath $dbPath -IncludeCommandLine:$IncludeCommandLine

$json = $results | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText($OutJson, $json, [System.Text.UTF8Encoding]::new($true))

$maliciousCount = @($results | Where-Object { $_.RiskLevel -eq "惡意" }).Count
$unknownCount   = @($results | Where-Object { $_.RiskLevel -eq "不明" }).Count
$normalCount    = @($results | Where-Object { $_.RiskLevel -eq "正常" }).Count

Write-Host "已收集 $($results.Count) 隻執行中程式 (初篩：惡意 $maliciousCount / 不明 $unknownCount / 正常 $normalCount)"
Write-Host "JSON 已輸出至: $OutJson"
