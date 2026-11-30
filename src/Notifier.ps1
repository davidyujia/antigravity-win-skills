function Send-SecurityAlertNotification {
    param(
        [Parameter(Mandatory = $true)]
        [System.Collections.IEnumerable]$ScanResults,
        [Parameter(Mandatory = $true)]
        [string]$ReportPath,
        [switch]$NoDesktopNotify
    )

    $items = @($ScanResults)
    $malicious = @($items | Where-Object { $_.RiskLevel -eq "惡意" })
    $unknown   = @($items | Where-Object { $_.RiskLevel -eq "不明" })
    $normal    = @($items | Where-Object { $_.RiskLevel -eq "正常" })

    Write-Host ""
    Write-Host "================ 掃描結果摘要 ================" -ForegroundColor Cyan
    Write-Host ("總計掃描程式: {0} 隻" -f $items.Count)
    Write-Host ("  [惡意] : {0} 隻" -f $malicious.Count) -ForegroundColor $(if ($malicious.Count -gt 0) { "Red" } else { "Gray" })
    Write-Host ("  [不明] : {0} 隻" -f $unknown.Count)   -ForegroundColor $(if ($unknown.Count -gt 0) { "Yellow" } else { "Gray" })
    Write-Host ("  [正常] : {0} 隻" -f $normal.Count)    -ForegroundColor Green
    Write-Host ("HTML 報告已儲存至: {0}" -f $ReportPath) -ForegroundColor Cyan
    Write-Host "==============================================" -ForegroundColor Cyan

    if ($malicious.Count -gt 0) {
        Write-Host "`n[警告] 偵測到疑似惡意程式：" -ForegroundColor Red
        foreach ($m in $malicious) {
            Write-Host ("  - {0} (PID: {1}) | {2}" -f $m.Name, $m.ProcessId, $m.Reason) -ForegroundColor Red
        }
    }

    if ($unknown.Count -gt 0) {
        Write-Host "`n[注意] 偵測到不明程式（建議確認）：" -ForegroundColor Yellow
        $preview = $unknown | Select-Object -First 10
        foreach ($u in $preview) {
            Write-Host ("  - {0} (PID: {1}) | {2}" -f $u.Name, $u.ProcessId, $u.Reason) -ForegroundColor Yellow
        }
        if ($unknown.Count -gt 10) {
            Write-Host ("  ... 另有 {0} 隻不明程式，請於 HTML 報告中查看完整清單。" -f ($unknown.Count - 10)) -ForegroundColor Yellow
        }
    }

    if ($NoDesktopNotify) {
        return
    }

    if ($malicious.Count -eq 0 -and $unknown.Count -eq 0) {
        $title = "程式安全掃描完成"
        $message = "共掃描 $($items.Count) 隻程式，未發現惡意或不明程式。"
        $iconLevel = "Info"
    } elseif ($malicious.Count -gt 0) {
        $title = "安全警告：偵測到疑似惡意程式！"
        $message = "發現 $($malicious.Count) 隻惡意程式、$($unknown.Count) 隻不明程式。請立即檢視 HTML 掃描報告。"
        $iconLevel = "Error"
    } else {
        $title = "安全提醒：偵測到不明程式"
        $message = "發現 $($unknown.Count) 隻不明程式（無惡意程式）。建議開啟 HTML 報告確認用途。"
        $iconLevel = "Warning"
    }

    try {
        if ([Environment]::UserInteractive) {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop

            $iconType = switch ($iconLevel) {
                "Error"   { [System.Windows.Forms.ToolTipIcon]::Error }
                "Warning" { [System.Windows.Forms.ToolTipIcon]::Warning }
                default   { [System.Windows.Forms.ToolTipIcon]::Info }
            }

            $notify = New-Object System.Windows.Forms.NotifyIcon
            $notify.Icon = if ($malicious.Count -gt 0) {
                [System.Drawing.SystemIcons]::Error
            } elseif ($unknown.Count -gt 0) {
                [System.Drawing.SystemIcons]::Warning
            } else {
                [System.Drawing.SystemIcons]::Information
            }
            $notify.Visible = $true
            $notify.BalloonTipIcon = $iconType
            $notify.BalloonTipTitle = $title
            $notify.BalloonTipText = $message
            $notify.ShowBalloonTip(5000)
            Start-Sleep -Milliseconds 1500
            $notify.Dispose()
        }
    } catch {
        # 非互動式或無桌面環境時略過桌面氣泡通知，保留主控台通知
    }
}
