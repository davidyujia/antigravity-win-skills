param(
    [string]$InJson = "",
    [string]$OutputDir = "",
    [switch]$OpenReport,
    [switch]$NoDesktopNotify
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..\..")).Path
. (Join-Path $projectRoot "src\FpsHtmlReport.ps1")

if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $projectRoot "reports"
}
if ([string]::IsNullOrWhiteSpace($InJson)) {
    $InJson = Join-Path $OutputDir "fps_diagnostics.json"
}
if (-not (Test-Path -LiteralPath $InJson)) {
    throw "找不到診斷資料 JSON: $InJson"
}

$jsonText = [System.IO.File]::ReadAllText($InJson, [System.Text.Encoding]::UTF8)
$diagData = $jsonText | ConvertFrom-Json

# 確保 Findings 嚴格依「高 (1) -> 中 (2) -> 正常 (3)」排序
$rawFindings = @($diagData.Findings)
foreach ($f in $rawFindings) {
    $order = switch ($f.Severity) {
        "高" { 1 }
        "中" { 2 }
        default { 3 }
    }
    $f | Add-Member -NotePropertyName "SortOrder" -NotePropertyValue $order -Force
}
$sortedFindings = @($rawFindings | Sort-Object SortOrder, Category, Title)
$diagData | Add-Member -NotePropertyName "Findings" -NotePropertyValue $sortedFindings -Force

$now = Get-Date
$timestamp = $now.ToString("yyyyMMdd_HHmmss")
$reportPath = Join-Path $OutputDir "fps_diag_$timestamp.html"
$latestPath = Join-Path $OutputDir "latest_fps_report.html"

New-GameFpsHtmlReport -DiagnosticData $diagData -OutputPath $reportPath
New-GameFpsHtmlReport -DiagnosticData $diagData -OutputPath $latestPath

$highCount   = @($sortedFindings | Where-Object { $_.Severity -eq "高" }).Count
$medCount    = @($sortedFindings | Where-Object { $_.Severity -eq "中" }).Count
$normalCount = @($sortedFindings | Where-Object { $_.Severity -eq "正常" }).Count

Write-Host ""
Write-Host "================ 遊戲掉幀診斷摘要 ================" -ForegroundColor Cyan
Write-Host ("  [高風險] : {0} 項" -f $highCount)   -ForegroundColor $(if ($highCount -gt 0) { "Red" } else { "Gray" })
Write-Host ("  [警告]   : {0} 項" -f $medCount)    -ForegroundColor $(if ($medCount -gt 0) { "Yellow" } else { "Gray" })
Write-Host ("  [正常]   : {0} 項" -f $normalCount) -ForegroundColor Green
Write-Host ("HTML 報告已儲存至: {0}" -f $reportPath) -ForegroundColor Cyan
Write-Host ("最新報告連結:      {0}" -f $latestPath) -ForegroundColor Cyan
Write-Host "==================================================" -ForegroundColor Cyan

if (-not $NoDesktopNotify) {
    try {
        if ([Environment]::UserInteractive) {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop

            $title = if ($highCount -gt 0) {
                "遊戲掉幀診斷：發現 $highCount 項高風險原因"
            } elseif ($medCount -gt 0) {
                "遊戲掉幀診斷：發現 $medCount 項潛在干擾"
            } else {
                "遊戲掉幀診斷完成：目前系統指標正常"
            }

            $msg = if ($highCount -gt 0) {
                $first = ($sortedFindings | Where-Object { $_.Severity -eq "高" } | Select-Object -First 1).Title
                "首要異常：$first。請開啟 HTML 報告檢視完整分析。"
            } else {
                "詳細數據與建議已寫入 HTML 診斷報告。"
            }

            $notify = New-Object System.Windows.Forms.NotifyIcon
            $notify.Icon = if ($highCount -gt 0) {
                [System.Drawing.SystemIcons]::Error
            } elseif ($medCount -gt 0) {
                [System.Drawing.SystemIcons]::Warning
            } else {
                [System.Drawing.SystemIcons]::Information
            }
            $notify.Visible = $true
            $notify.BalloonTipIcon = if ($highCount -gt 0) {
                [System.Windows.Forms.ToolTipIcon]::Error
            } elseif ($medCount -gt 0) {
                [System.Windows.Forms.ToolTipIcon]::Warning
            } else {
                [System.Windows.Forms.ToolTipIcon]::Info
            }
            $notify.BalloonTipTitle = $title
            $notify.BalloonTipText = $msg
            $notify.ShowBalloonTip(5000)
            Start-Sleep -Milliseconds 1500
            $notify.Dispose()
        }
    } catch {}
}

if ($OpenReport) {
    Start-Process $reportPath
}
