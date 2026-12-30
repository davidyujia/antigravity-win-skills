#requires -Version 5.1

function ConvertTo-FpsHtmlEncoded {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function Format-MetricOrDash {
    param($Value, [string]$Suffix = "")
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        return "—"
    }
    return "$Value$Suffix"
}

function New-GameFpsHtmlReport {
    param(
        [Parameter(Mandatory = $true)]
        $DiagnosticData,
        [Parameter(Mandatory = $true)]
        [string]$OutputPath
    )

    $findings = @($DiagnosticData.Findings)
    $highCount   = @($findings | Where-Object { $_.Severity -eq "高" }).Count
    $medCount    = @($findings | Where-Object { $_.Severity -eq "中" }).Count
    $normalCount = @($findings | Where-Object { $_.Severity -eq "正常" }).Count

    $overallLabel = if ($highCount -gt 0) {
        "偵測到 $highCount 項高風險掉幀原因"
    } elseif ($medCount -gt 0) {
        "偵測到 $medCount 項潛在干擾因素"
    } else {
        "目前系統指標大致正常"
    }
    $overallClass = if ($highCount -gt 0) { "status-high" } elseif ($medCount -gt 0) { "status-med" } else { "status-ok" }

    # AI Analysis block
    $aiHtml = ""
    if ($null -ne $DiagnosticData.AiAnalysis -and -not [string]::IsNullOrWhiteSpace([string]$DiagnosticData.AiAnalysis.Summary)) {
        $encSummary = ConvertTo-FpsHtmlEncoded ([string]$DiagnosticData.AiAnalysis.Summary)
        $causesLi = ""
        foreach ($c in @($DiagnosticData.AiAnalysis.LikelyRootCauses)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$c)) {
                $causesLi += "<li>$(ConvertTo-FpsHtmlEncoded ([string]$c))</li>"
            }
        }
        $actionsLi = ""
        foreach ($a in @($DiagnosticData.AiAnalysis.ImmediateActions)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$a)) {
                $actionsLi += "<li>$(ConvertTo-FpsHtmlEncoded ([string]$a))</li>"
            }
        }
        $tipsLi = ""
        foreach ($t in @($DiagnosticData.AiAnalysis.LongTermTips)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$t)) {
                $tipsLi += "<li>$(ConvertTo-FpsHtmlEncoded ([string]$t))</li>"
            }
        }

        $aiHtml = @"
    <section class="card ai-card">
      <div class="section-header">
        <h2>AI 綜合根因分析與處置建議</h2>
        <span class="pill pill-ai">AI 關聯研判</span>
      </div>
      <p class="ai-summary">$encSummary</p>
      <div class="ai-grid">
        $(if ($causesLi) { "<div class='ai-col'><h3>最可能原因</h3><ul>$causesLi</ul></div>" })
        $(if ($actionsLi) { "<div class='ai-col'><h3>立即恢復步驟</h3><ul>$actionsLi</ul></div>" })
        $(if ($tipsLi) { "<div class='ai-col'><h3>長期預防建議</h3><ul>$tipsLi</ul></div>" })
      </div>
    </section>
"@
    }

    # Warning banner if sandbox restricted
    $warnBanner = ""
    if ($DiagnosticData.Environment.IsSandboxRestricted) {
        $warnBanner = @"
    <div class="alert-banner">
      <strong>環境受限提醒：</strong>本次資料收集執行於受限沙盒中（僅可見 $($DiagnosticData.Environment.VisibleProcessCount) 個程序，CIM 可用：$($DiagnosticData.Environment.CimAvailable)），部分 CPU／硬碟／背景程式／事件日誌可能不完整。請於本機 PowerShell 重新執行以獲得完整診斷。
    </div>
"@
    }

    # Key Metric Cards
    $cpuLoad = Format-MetricOrDash $DiagnosticData.Cpu.CpuLoadPercent "%"
    $cpuPerf = Format-MetricOrDash $DiagnosticData.Cpu.ProcessorPerfPercent "%"
    $cpuFreq = Format-MetricOrDash $DiagnosticData.Cpu.LiveFrequencyMHz " MHz"

    $ramPct  = Format-MetricOrDash $DiagnosticData.Memory.RamUsedPercent "%"
    $ramFree = Format-MetricOrDash $DiagnosticData.Memory.AvailableRamMB " MB"
    $ramTot  = Format-MetricOrDash $DiagnosticData.Memory.TotalRamMB " MB"

    $nvGpus = @($DiagnosticData.NvidiaGpus)
    $gpuTitle = if ($nvGpus.Count -gt 0) { ConvertTo-FpsHtmlEncoded $nvGpus[0].Name } elseif (@($DiagnosticData.VideoControllers).Count -gt 0) { ConvertTo-FpsHtmlEncoded $DiagnosticData.VideoControllers[0].Name } else { "未偵測到獨立顯卡" }
    $gpuTemp  = if ($nvGpus.Count -gt 0) { Format-MetricOrDash $nvGpus[0].TemperatureC "°C" } else { "—" }
    $gpuUtil  = if ($nvGpus.Count -gt 0) { Format-MetricOrDash $nvGpus[0].GpuUtilPercent "%" } else { "—" }
    $gpuClk   = if ($nvGpus.Count -gt 0) { "$(Format-MetricOrDash $nvGpus[0].GraphicsClockMHz) / $(Format-MetricOrDash $nvGpus[0].MaxGraphicsClockMHz ' MHz')" } else { "—" }
    $vramText = if ($nvGpus.Count -gt 0) { "$(Format-MetricOrDash $nvGpus[0].VramUsedMB) / $(Format-MetricOrDash $nvGpus[0].VramTotalMB ' MiB') ($(Format-MetricOrDash $nvGpus[0].VramUsedPercent '%'))" } else { "—" }
    $pstate   = if ($nvGpus.Count -gt 0) { ConvertTo-FpsHtmlEncoded ([string]$nvGpus[0].PState) } else { "—" }

    $powerScheme = ConvertTo-FpsHtmlEncoded ([string]$DiagnosticData.Power.ActiveSchemeName)
    $powerLine   = ConvertTo-FpsHtmlEncoded ([string]$DiagnosticData.Power.PowerLineStatus)
    $batPct      = if ($null -ne $DiagnosticData.Power.BatteryPercent) { "$($DiagnosticData.Power.BatteryPercent)%" } else { "桌機/無電池" }

    # Findings table rows
    $findingsRows = New-Object System.Text.StringBuilder
    foreach ($f in $findings) {
        $badgeCls = switch ($f.Severity) { "高" { "badge-high" } "中" { "badge-med" } default { "badge-ok" } }
        $rowCls   = switch ($f.Severity) { "高" { "row-high" } "中" { "row-med" } default { "row-ok" } }
        $null = $findingsRows.AppendLine(@"
        <tr class="finding-row $rowCls" data-sev="$(ConvertTo-FpsHtmlEncoded $f.Severity)">
          <td><span class="badge $badgeCls">$(ConvertTo-FpsHtmlEncoded $f.Severity)</span></td>
          <td class="cat-col">$(ConvertTo-FpsHtmlEncoded $f.Category)</td>
          <td>
            <div class="finding-title">$(ConvertTo-FpsHtmlEncoded $f.Title)</div>
            <div class="finding-evidence"><code>$(ConvertTo-FpsHtmlEncoded $f.Evidence)</code></div>
          </td>
          <td class="suggest-col">$(ConvertTo-FpsHtmlEncoded $f.Suggestion)</td>
        </tr>
"@)
    }

    # Build Top Processes merged table (deduped by PID across Top CPU / GPU / Mem / Disk)
    $procMap = [ordered]@{}
    foreach ($bucket in @($DiagnosticData.TopProcesses.ByGpu, $DiagnosticData.TopProcesses.ByCpu, $DiagnosticData.TopProcesses.ByDiskIo, $DiagnosticData.TopProcesses.ByMemory)) {
        foreach ($p in @($bucket)) {
            if ($null -eq $p) { continue }
            $key = [string]$p.ProcessId
            if (-not $procMap.Contains($key)) {
                $procMap[$key] = $p
            }
        }
    }
    $rankedProcs = @($procMap.Values | Sort-Object @{ Expression = { [double]$_.CpuPercent + [double]$_.GpuPercent }; Descending = $true }, @{ Expression = { [double]$_.VramDedicatedMB }; Descending = $true }, @{ Expression = { [double]$_.MemoryMB }; Descending = $true } | Select-Object -First 25)

    $procRows = New-Object System.Text.StringBuilder
    foreach ($p in $rankedProcs) {
        $roleBadge = if (-not [string]::IsNullOrWhiteSpace([string]$p.CulpritRole)) {
            "<span class='tag-culprit'>$(ConvertTo-FpsHtmlEncoded $p.CulpritRole)</span>"
        } elseif ($p.IsTargetGame) {
            "<span class='tag-game'>目標遊戲</span>"
        } else { "" }

        $engInfo = if (-not [string]::IsNullOrWhiteSpace([string]$p.GpuEngines)) {
            "<div class='sub-meta'>$(ConvertTo-FpsHtmlEncoded $p.GpuEngines)</div>"
        } else { "" }

        $null = $procRows.AppendLine(@"
        <tr>
          <td>
            <div class="proc-name">$(ConvertTo-FpsHtmlEncoded $p.Name) <span class="pid-meta">(PID $($p.ProcessId))</span></div>
            $roleBadge
          </td>
          <td class="num-col">$($p.CpuPercent)%</td>
          <td class="num-col">$($p.GpuPercent)%$engInfo</td>
          <td class="num-col">$($p.VramDedicatedMB) / $($p.VramSharedMB) MB</td>
          <td class="num-col">$($p.MemoryMB) MB</td>
          <td class="num-col">$($p.DiskIoMBps) MB/s</td>
          <td>$(ConvertTo-FpsHtmlEncoded ([string]$p.PriorityClass))</td>
        </tr>
"@)
    }

    # Disk table rows
    $diskRows = New-Object System.Text.StringBuilder
    foreach ($d in @($DiagnosticData.DiskPerformance)) {
        $null = $diskRows.AppendLine(@"
        <tr>
          <td>$(ConvertTo-FpsHtmlEncoded $d.Name)</td>
          <td class="num-col">$($d.AvgPercentDiskTime)% (峰值 $($d.MaxPercentDiskTime)%)</td>
          <td class="num-col">$($d.AvgQueueLength)</td>
          <td class="num-col">$($d.MaxAvgReadMs) ms / $($d.MaxAvgWriteMs) ms</td>
          <td class="num-col">$($d.AvgReadMBps) / $($d.AvgWriteMBps) MB/s</td>
        </tr>
"@)
    }
    if ($diskRows.Length -eq 0) {
        $null = $diskRows.AppendLine("<tr><td colspan='5' class='empty-row'>無法取得磁碟效能資料（可能受限於沙盒權限）</td></tr>")
    }

    # Event Log rows
    $eventRows = New-Object System.Text.StringBuilder
    foreach ($ev in @($DiagnosticData.RecentEvents.Items)) {
        $evBadge = if ($ev.Severity -eq "高") { "badge-high" } else { "badge-med" }
        $null = $eventRows.AppendLine(@"
        <tr>
          <td>$(ConvertTo-FpsHtmlEncoded $ev.TimeCreated)</td>
          <td><span class="badge $evBadge">$(ConvertTo-FpsHtmlEncoded $ev.Category)</span></td>
          <td>$(ConvertTo-FpsHtmlEncoded $ev.Provider) (ID $($ev.EventId))</td>
          <td class="msg-col">$(ConvertTo-FpsHtmlEncoded $ev.Message)</td>
        </tr>
"@)
    }
    if ($eventRows.Length -eq 0) {
        $emptyEvMsg = if ($DiagnosticData.RecentEvents.AccessDenied) {
            "事件檢視器存取被拒（請於本機 PowerShell 執行）"
        } else {
            "過去 $($DiagnosticData.RecentEvents.LookbackMins) 分鐘內未發現 GPU TDR、CPU 降頻或磁碟逾時事件"
        }
        $null = $eventRows.AppendLine("<tr><td colspan='4' class='empty-row'>$emptyEvMsg</td></tr>")
    }

    $encHost = ConvertTo-FpsHtmlEncoded ([string]$DiagnosticData.Environment.ComputerName)
    $encUser = ConvertTo-FpsHtmlEncoded ([string]$DiagnosticData.Environment.UserName)
    $encTime = ConvertTo-FpsHtmlEncoded ([string]$DiagnosticData.CollectedAt)
    $encCpuName = ConvertTo-FpsHtmlEncoded ([string]$DiagnosticData.Cpu.Name)

    $html = @"
<!DOCTYPE html>
<html lang="zh-Hant">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>遊戲掉幀與卡頓診斷報告 - $encHost</title>
<style>
  :root {
    --bg: #0f172a;
    --surface: #1e293b;
    --surface-2: #0b1220;
    --border: #334155;
    --text: #e2e8f0;
    --muted: #94a3b8;
    --high: #ef4444;
    --high-bg: rgba(239, 68, 68, 0.14);
    --med: #f59e0b;
    --med-bg: rgba(245, 158, 11, 0.14);
    --ok: #22c55e;
    --ok-bg: rgba(34, 197, 94, 0.14);
    --accent: #38bdf8;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    padding: 24px;
    background: var(--bg);
    color: var(--text);
    font-family: "Segoe UI", "Microsoft JhengHei", system-ui, sans-serif;
    line-height: 1.5;
  }
  .container { max-width: 1320px; margin: 0 auto; }
  header {
    display: flex;
    flex-wrap: wrap;
    justify-content: space-between;
    align-items: center;
    gap: 16px;
    margin-bottom: 20px;
    padding-bottom: 16px;
    border-bottom: 1px solid var(--border);
  }
  h1 { margin: 0; font-size: 24px; letter-spacing: 0.3px; }
  .meta { color: var(--muted); font-size: 13px; margin-top: 4px; }
  .status-pill {
    padding: 8px 16px;
    border-radius: 999px;
    font-weight: 700;
    font-size: 14px;
  }
  .status-high { background: var(--high-bg); color: #fca5a5; border: 1px solid var(--high); }
  .status-med  { background: var(--med-bg);  color: #fcd34d; border: 1px solid var(--med); }
  .status-ok   { background: var(--ok-bg);   color: #86efac; border: 1px solid var(--ok); }

  .alert-banner {
    background: var(--med-bg);
    border: 1px solid var(--med);
    color: #fde68a;
    padding: 12px 16px;
    border-radius: 10px;
    margin-bottom: 18px;
    font-size: 14px;
  }

  .kpi-grid {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(240px, 1fr));
    gap: 14px;
    margin-bottom: 20px;
  }
  .kpi {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 12px;
    padding: 14px 16px;
  }
  .kpi-label { color: var(--muted); font-size: 12px; text-transform: uppercase; letter-spacing: 0.6px; }
  .kpi-value { font-size: 22px; font-weight: 700; margin: 4px 0; color: #f8fafc; }
  .kpi-sub   { font-size: 12px; color: var(--muted); }

  .card {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 12px;
    padding: 18px;
    margin-bottom: 20px;
  }
  .ai-card {
    border-color: var(--accent);
    background: linear-gradient(180deg, rgba(56, 189, 248, 0.08), var(--surface));
  }
  .section-header {
    display: flex;
    flex-wrap: wrap;
    justify-content: space-between;
    align-items: center;
    gap: 12px;
    margin-bottom: 14px;
  }
  h2 { margin: 0; font-size: 17px; }
  h3 { margin: 0 0 8px 0; font-size: 14px; color: var(--accent); }
  .pill { font-size: 12px; padding: 3px 10px; border-radius: 999px; font-weight: 600; }
  .pill-ai { background: rgba(56,189,248,0.16); color: #7dd3fc; border: 1px solid var(--accent); }

  .ai-summary { margin: 0 0 14px 0; font-size: 15px; }
  .ai-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 14px; }
  .ai-col { background: var(--surface-2); border: 1px solid var(--border); border-radius: 8px; padding: 12px 14px; }
  .ai-col ul { margin: 0; padding-left: 18px; font-size: 13.5px; }
  .ai-col li { margin-bottom: 6px; }

  .filter-bar { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
  .filter-btn {
    background: var(--surface-2);
    color: var(--text);
    border: 1px solid var(--border);
    padding: 5px 12px;
    border-radius: 8px;
    cursor: pointer;
    font-size: 13px;
  }
  .filter-btn.active { background: var(--accent); color: #0f172a; border-color: var(--accent); font-weight: 700; }

  .table-wrap { overflow-x: auto; }
  table { width: 100%; border-collapse: collapse; font-size: 13.5px; }
  th, td { padding: 10px 12px; border-bottom: 1px solid var(--border); text-align: left; vertical-align: top; }
  th { color: var(--muted); font-weight: 600; background: var(--surface-2); white-space: nowrap; }
  tr.row-high { background: rgba(239, 68, 68, 0.06); }
  tr.row-med  { background: rgba(245, 158, 11, 0.05); }

  .badge {
    display: inline-block;
    padding: 2px 9px;
    border-radius: 999px;
    font-size: 12px;
    font-weight: 700;
    white-space: nowrap;
  }
  .badge-high { background: var(--high-bg); color: #fca5a5; border: 1px solid var(--high); }
  .badge-med  { background: var(--med-bg);  color: #fcd34d; border: 1px solid var(--med); }
  .badge-ok   { background: var(--ok-bg);   color: #86efac; border: 1px solid var(--ok); }

  .finding-title { font-weight: 700; color: #f8fafc; margin-bottom: 4px; }
  .finding-evidence code {
    display: inline-block;
    background: var(--surface-2);
    padding: 3px 6px;
    border-radius: 5px;
    font-size: 12px;
    color: #cbd5e1;
    word-break: break-all;
  }
  .cat-col { white-space: nowrap; font-weight: 600; color: #cbd5e1; }
  .suggest-col { min-width: 260px; color: #cbd5e1; }
  .num-col { text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
  .proc-name { font-weight: 600; color: #f8fafc; }
  .pid-meta, .sub-meta { color: var(--muted); font-size: 11.5px; }
  .tag-culprit {
    display: inline-block;
    margin-top: 3px;
    background: rgba(245, 158, 11, 0.16);
    color: #fcd34d;
    padding: 1px 7px;
    border-radius: 4px;
    font-size: 11px;
  }
  .tag-game {
    display: inline-block;
    margin-top: 3px;
    background: rgba(56, 189, 248, 0.18);
    color: #7dd3fc;
    padding: 1px 7px;
    border-radius: 4px;
    font-size: 11px;
  }
  .msg-col { font-size: 12.5px; color: #cbd5e1; max-width: 520px; }
  .empty-row { text-align: center; color: var(--muted); padding: 16px; }
</style>
</head>
<body>
  <div class="container">
    <header>
      <div>
        <h1>遊戲突然掉幀與卡頓診斷報告</h1>
        <div class="meta">主機：$encHost &middot; 使用者：$encUser &middot; 掃描時間：$encTime &middot; 取樣視窗：$($DiagnosticData.SampleSeconds) 秒 &middot; 系統管理員：$($DiagnosticData.Environment.IsAdmin)</div>
      </div>
      <div class="status-pill $overallClass">$overallLabel</div>
    </header>

    $warnBanner
    $aiHtml

    <section class="kpi-grid">
      <div class="kpi">
        <div class="kpi-label">GPU 狀態 ($gpuTitle)</div>
        <div class="kpi-value">溫度 $gpuTemp &middot; 負載 $gpuUtil</div>
        <div class="kpi-sub">時脈：$gpuClk &middot; PState：$pstate</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">VRAM 顯存使用</div>
        <div class="kpi-value">$vramText</div>
        <div class="kpi-sub">遊戲設定 HAGS：$(ConvertTo-FpsHtmlEncoded ([string]$DiagnosticData.GamingSettings.HagsLabel))</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">CPU 負載與效能 ($encCpuName)</div>
        <div class="kpi-value">$cpuLoad &middot; 效能 $cpuPerf</div>
        <div class="kpi-sub">即時頻率：$cpuFreq &middot; 邏輯核心：$($DiagnosticData.Cpu.LogicalProcessors)</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">記憶體與供電</div>
        <div class="kpi-value">RAM $ramPct &middot; 電源 $powerLine</div>
        <div class="kpi-sub">可用 $ramFree / $ramTot &middot; $powerScheme ($batPct)</div>
      </div>
    </section>

    <section class="card">
      <div class="section-header">
        <h2>自動異常檢查結果 (高風險 $highCount / 警告 $medCount / 正常 $normalCount)</h2>
        <div class="filter-bar">
          <button class="filter-btn active" onclick="filterFindings('ALL', this)">全部 ($($findings.Count))</button>
          <button class="filter-btn" onclick="filterFindings('高', this)">高風險 ($highCount)</button>
          <button class="filter-btn" onclick="filterFindings('中', this)">警告 ($medCount)</button>
          <button class="filter-btn" onclick="filterFindings('正常', this)">正常 ($normalCount)</button>
        </div>
      </div>
      <div class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>風險</th>
              <th>分類</th>
              <th>偵測結果與證據數據</th>
              <th>建議處理方式</th>
            </tr>
          </thead>
          <tbody>
            $($findingsRows.ToString())
          </tbody>
        </table>
      </div>
    </section>

    <section class="card">
      <div class="section-header">
        <h2>即時高耗用程式清單 (依 CPU / GPU / VRAM / 磁碟排序)</h2>
      </div>
      <div class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>程式名稱</th>
              <th class="num-col">即時 CPU%</th>
              <th class="num-col">即時 GPU%</th>
              <th class="num-col">專用 / 共用 VRAM</th>
              <th class="num-col">記憶體</th>
              <th class="num-col">磁碟 I/O</th>
              <th>優先權</th>
            </tr>
          </thead>
          <tbody>
            $($procRows.ToString())
          </tbody>
        </table>
      </div>
    </section>

    <section class="card">
      <div class="section-header">
        <h2>實體磁碟 I/O 與延遲</h2>
      </div>
      <div class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>磁碟</th>
              <th class="num-col">忙碌時間</th>
              <th class="num-col">平均佇列</th>
              <th class="num-col">最大讀/寫延遲</th>
              <th class="num-col">平均讀/寫速度</th>
            </tr>
          </thead>
          <tbody>
            $($diskRows.ToString())
          </tbody>
        </table>
      </div>
    </section>

    <section class="card">
      <div class="section-header">
        <h2>近期關鍵 Windows 事件 (過去 $($DiagnosticData.RecentEvents.LookbackMins) 分鐘)</h2>
      </div>
      <div class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>發生時間</th>
              <th>類型</th>
              <th>來源 / Event ID</th>
              <th>訊息摘要</th>
            </tr>
          </thead>
          <tbody>
            $($eventRows.ToString())
          </tbody>
        </table>
      </div>
    </section>
  </div>

<script>
function filterFindings(sev, btn) {
  document.querySelectorAll('.filter-btn').forEach(function(b) { b.classList.remove('active'); });
  btn.classList.add('active');
  document.querySelectorAll('.finding-row').forEach(function(row) {
    if (sev === 'ALL' || row.getAttribute('data-sev') === sev) {
      row.style.display = '';
    } else {
      row.style.display = 'none';
    }
  });
}
</script>
</body>
</html>
"@

    $dir = Split-Path -Parent $OutputPath
    if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($OutputPath, $html, [System.Text.UTF8Encoding]::new($true))
}
