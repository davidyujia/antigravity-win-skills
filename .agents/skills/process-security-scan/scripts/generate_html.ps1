param(
    [string]$InJson = "",
    [string]$OutputDir = "",
    [switch]$OpenReport,
    [switch]$NoDesktopNotify
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..\..")).Path
. (Join-Path $projectRoot "src\HtmlReport.ps1")
. (Join-Path $projectRoot "src\Notifier.ps1")

if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $projectRoot "reports"
}
if ([string]::IsNullOrWhiteSpace($InJson)) {
    $InJson = Join-Path $OutputDir "collected_processes.json"
}
if (-not (Test-Path -LiteralPath $InJson)) {
    throw "找不到輸入的程式清單 JSON: $InJson"
}

$jsonText = [System.IO.File]::ReadAllText($InJson, [System.Text.Encoding]::UTF8)
$parsed = $jsonText | ConvertFrom-Json
$rawItems = if ($parsed -is [System.Array]) { $parsed } else { @($parsed) }

# 確保 SortOrder 與 RiskLevel 嚴格一致：惡意 (1) -> 不明 (2) -> 正常 (3)
foreach ($item in $rawItems) {
    $order = switch ($item.RiskLevel) {
        "惡意" { 1 }
        "不明" { 2 }
        default { 3 }
    }
    $item | Add-Member -NotePropertyName "SortOrder" -NotePropertyValue $order -Force
}

$sortedItems = $rawItems | Sort-Object SortOrder, @{ Expression = { [double]$_.MemoryMB }; Descending = $true }, Name

$scanTime = Get-Date
$timestamp = $scanTime.ToString("yyyyMMdd_HHmmss")
$formattedTime = $scanTime.ToString("yyyy-MM-dd HH:mm:ss")

$reportPath = Join-Path $OutputDir "scan_report_$timestamp.html"
$latestPath = Join-Path $OutputDir "latest_report.html"

New-ProcessSecurityHtmlReport -ScanResults $sortedItems -OutputPath $reportPath -ScanTime $formattedTime
New-ProcessSecurityHtmlReport -ScanResults $sortedItems -OutputPath $latestPath -ScanTime $formattedTime

Send-SecurityAlertNotification -ScanResults $sortedItems -ReportPath $reportPath -NoDesktopNotify:$NoDesktopNotify

if ($OpenReport) {
    Start-Process $reportPath
}
