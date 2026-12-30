param(
    [string]$OutJson = "",
    [int]$SampleSeconds = 3,
    [int]$EventLookbackMinutes = 60,
    [string]$GameProcess = ""
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..\..")).Path
. (Join-Path $projectRoot "src\FpsDiagnostics.ps1")

if ([string]::IsNullOrWhiteSpace($OutJson)) {
    $reportsDir = Join-Path $projectRoot "reports"
    if (-not (Test-Path -LiteralPath $reportsDir)) {
        New-Item -ItemType Directory -Path $reportsDir -Force | Out-Null
    }
    $OutJson = Join-Path $reportsDir "fps_diagnostics.json"
}

Write-Host "正在進行遊戲掉幀診斷即時取樣 (${SampleSeconds} 秒)..." -ForegroundColor Cyan
$result = Invoke-GameFpsDropDiagnostics `
    -SampleSeconds $SampleSeconds `
    -EventLookbackMinutes $EventLookbackMinutes `
    -GameProcess $GameProcess

$json = $result | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($OutJson, $json, [System.Text.UTF8Encoding]::new($true))

$highCount   = @($result.Findings | Where-Object { $_.Severity -eq "高" }).Count
$medCount    = @($result.Findings | Where-Object { $_.Severity -eq "中" }).Count
$normalCount = @($result.Findings | Where-Object { $_.Severity -eq "正常" }).Count

Write-Host ("診斷資料收集完成 (高風險: {0} / 警告: {1} / 正常: {2})" -f $highCount, $medCount, $normalCount) -ForegroundColor Cyan
Write-Host ("環境狀態: IsAdmin={0} | CimAvailable={1} | VisibleProcesses={2} | IsSandboxRestricted={3}" -f `
    $result.Environment.IsAdmin, `
    $result.Environment.CimAvailable, `
    $result.Environment.VisibleProcessCount, `
    $result.Environment.IsSandboxRestricted)

if ($result.Environment.IsSandboxRestricted) {
    Write-Host "[提醒] 目前處於受限沙盒環境，建議於非沙盒或本機 PowerShell 重新執行以取得完整程序與效能計數器資料。" -ForegroundColor Yellow
}

if ($highCount -gt 0) {
    Write-Host "`n[高風險發現]：" -ForegroundColor Red
    foreach ($f in ($result.Findings | Where-Object { $_.Severity -eq "高" })) {
        Write-Host ("  - [{0}] {1} | {2}" -f $f.Category, $f.Title, $f.Evidence) -ForegroundColor Red
    }
}

Write-Host "JSON 已輸出至: $OutJson"
