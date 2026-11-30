function ConvertTo-HtmlEncoded {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function New-TruncatedFieldHtml {
    param(
        [string]$RawText,
        [int]$MaxLength = 52,
        [int]$HeadLength = 20,
        [int]$TailLength = 26,
        [string]$PrefixHtml = "",
        [string]$CssClass = "path-text"
    )

    if ([string]::IsNullOrWhiteSpace($RawText)) {
        return ""
    }

    $encFull = ConvertTo-HtmlEncoded $RawText
    if ($RawText.Length -le $MaxLength -or ($HeadLength + $TailLength + 5) -ge $RawText.Length) {
        return "<div class='$CssClass'>$PrefixHtml<code>$encFull</code></div>"
    }

    $shortText = $RawText.Substring(0, $HeadLength) + " ... " + $RawText.Substring($RawText.Length - $TailLength)
    $encShort = ConvertTo-HtmlEncoded $shortText

    return @"
<div class="$CssClass">$PrefixHtml<span class="trunc-wrap"><code class="trunc-short" title="$encFull">$encShort</code><code class="trunc-full" style="display:none;">$encFull</code> <button type="button" class="toggle-btn" onclick="toggleExpand(this)">展開</button></span></div>
"@
}

function New-ProcessSecurityHtmlReport {
    param(
        [Parameter(Mandatory = $true)]
        [System.Collections.IEnumerable]$ScanResults,
        [Parameter(Mandatory = $true)]
        [string]$OutputPath,
        [string]$ScanTime = (Get-Date -Format "yyyy-MM-dd HH:mm:ss"),
        [string]$ComputerName = $env:COMPUTERNAME,
        [string]$UserName = $env:USERNAME
    )

    $items = @($ScanResults)
    $totalCount = $items.Count
    $maliciousCount = @($items | Where-Object { $_.RiskLevel -eq "惡意" }).Count
    $unknownCount   = @($items | Where-Object { $_.RiskLevel -eq "不明" }).Count
    $normalCount    = @($items | Where-Object { $_.RiskLevel -eq "正常" }).Count

    $rowsBuilder = New-Object System.Text.StringBuilder

    foreach ($item in $items) {
        $badgeClass = switch ($item.RiskLevel) {
            "惡意" { "badge-malicious" }
            "不明" { "badge-unknown" }
            default { "badge-normal" }
        }
        $rowClass = switch ($item.RiskLevel) {
            "惡意" { "row-malicious" }
            "不明" { "row-unknown" }
            default { "row-normal" }
        }

        $encRisk    = ConvertTo-HtmlEncoded $item.RiskLevel
        $encName    = ConvertTo-HtmlEncoded $item.Name
        $encCat     = ConvertTo-HtmlEncoded $item.Category
        $encPurpose = ConvertTo-HtmlEncoded $item.Purpose
        $encReason  = ConvertTo-HtmlEncoded $item.Reason
        $encSig     = ConvertTo-HtmlEncoded $item.SignatureStatus
        $encSigner  = ConvertTo-HtmlEncoded $item.Signer
        $encNet     = ConvertTo-HtmlEncoded $item.Network

        $pathHtml = New-TruncatedFieldHtml -RawText ([string]$item.ExecutablePath) -MaxLength 44 -HeadLength 16 -TailLength 22 -CssClass "path-text"
        $cmdHtml  = New-TruncatedFieldHtml -RawText ([string]$item.CommandLine) -MaxLength 52 -HeadLength 18 -TailLength 26 -CssClass "cmdline"
        $svcHtml  = ""
        if ($item.PSObject.Properties["HostedServices"] -and -not [string]::IsNullOrWhiteSpace([string]$item.HostedServices)) {
            $svcHtml = New-TruncatedFieldHtml -RawText ([string]$item.HostedServices) -MaxLength 52 -HeadLength 18 -TailLength 26 -PrefixHtml "<strong>承載服務：</strong>" -CssClass "cmdline"
        }
        $cmdColHtml = if ([string]::IsNullOrWhiteSpace($cmdHtml) -and [string]::IsNullOrWhiteSpace($svcHtml)) {
            "<div class='cmdline'>無</div>"
        } else {
            "$cmdHtml`n            $svcHtml"
        }
        $netHtml = New-TruncatedFieldHtml -RawText ([string]$item.Network) -MaxLength 34 -HeadLength 14 -TailLength 15 -CssClass "net-col-text"

        $null = $rowsBuilder.AppendLine(@"
        <tr class="proc-row $rowClass" data-risk="$encRisk">
          <td>
            <span class="badge $badgeClass">$encRisk</span>
          </td>
          <td>
            <div class="proc-name">$encName</div>
            <div class="proc-meta">PID: $($item.ProcessId) &middot; PPID: $($item.ParentProcessId) &middot; $encCat</div>
          </td>
          <td>
            <div class="purpose-text">$encPurpose</div>
            <div class="reason-text"><strong>判斷依據：</strong>$encReason</div>
          </td>
          <td>
            <div class="sig-status">$encSig</div>
            <div class="sig-signer">$encSigner</div>
          </td>
          <td>
            $pathHtml
          </td>
          <td>
            $cmdColHtml
          </td>
          <td class="num-col">
            <div>$($item.MemoryMB) MB</div>
          </td>
          <td class="net-col">
            $netHtml
          </td>
        </tr>
"@)
    }

    $encHost = ConvertTo-HtmlEncoded $ComputerName
    $encUser = ConvertTo-HtmlEncoded $UserName
    $encTime = ConvertTo-HtmlEncoded $ScanTime

    $html = @"
<!DOCTYPE html>
<html lang="zh-Hant">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>電腦執行程式安全掃描報告 - $encHost</title>
  <style>
    :root {
      --bg: #0f172a;
      --surface: #1e293b;
      --surface-alt: #162032;
      --border: #334155;
      --text: #f1f5f9;
      --muted: #94a3b8;
      --malicious: #ef4444;
      --malicious-bg: rgba(239, 68, 68, 0.14);
      --unknown: #f59e0b;
      --unknown-bg: rgba(245, 158, 11, 0.14);
      --normal: #10b981;
      --normal-bg: rgba(16, 185, 129, 0.14);
      --accent: #38bdf8;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: "Segoe UI", "Microsoft JhengHei", system-ui, -apple-system, sans-serif;
      background: var(--bg);
      color: var(--text);
      line-height: 1.55;
    }
    .container {
      max-width: 1440px;
      margin: 0 auto;
      padding: 28px 24px 60px;
    }
    header {
      display: flex;
      flex-wrap: wrap;
      justify-content: space-between;
      align-items: flex-end;
      gap: 16px;
      margin-bottom: 24px;
      border-bottom: 1px solid var(--border);
      padding-bottom: 18px;
    }
    h1 {
      margin: 0 0 6px;
      font-size: 1.65rem;
      font-weight: 700;
      letter-spacing: 0.01em;
    }
    .subtitle {
      color: var(--muted);
      font-size: 0.92rem;
    }
    .cards {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(210px, 1fr));
      gap: 16px;
      margin-bottom: 24px;
    }
    .card {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 18px 20px;
    }
    .card-label {
      font-size: 0.88rem;
      color: var(--muted);
      margin-bottom: 6px;
    }
    .card-value {
      font-size: 2rem;
      font-weight: 700;
    }
    .card.malicious { border-left: 4px solid var(--malicious); }
    .card.malicious .card-value { color: var(--malicious); }
    .card.unknown { border-left: 4px solid var(--unknown); }
    .card.unknown .card-value { color: var(--unknown); }
    .card.normal { border-left: 4px solid var(--normal); }
    .card.normal .card-value { color: var(--normal); }
    .card.total { border-left: 4px solid var(--accent); }
    .card.total .card-value { color: var(--accent); }

    .toolbar {
      display: flex;
      flex-wrap: wrap;
      gap: 12px;
      align-items: center;
      justify-content: space-between;
      margin-bottom: 16px;
      background: var(--surface);
      padding: 14px 16px;
      border-radius: 12px;
      border: 1px solid var(--border);
    }
    .filter-group {
      display: flex;
      flex-wrap: wrap;
      gap: 8px;
    }
    .filter-btn {
      background: var(--surface-alt);
      color: var(--text);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 7px 14px;
      cursor: pointer;
      font-size: 0.9rem;
      font-weight: 600;
      transition: all 0.15s ease;
    }
    .filter-btn:hover { border-color: var(--accent); }
    .filter-btn.active {
      background: var(--accent);
      color: #0f172a;
      border-color: var(--accent);
    }
    .search-box {
      flex: 1 1 260px;
      max-width: 420px;
      padding: 8px 12px;
      border-radius: 8px;
      border: 1px solid var(--border);
      background: var(--bg);
      color: var(--text);
      font-size: 0.92rem;
    }
    .search-box:focus {
      outline: none;
      border-color: var(--accent);
    }
    .table-wrap {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 12px;
      overflow-x: auto;
    }
    table {
      width: 100%;
      border-collapse: collapse;
      font-size: 0.9rem;
    }
    th {
      text-align: left;
      padding: 13px 14px;
      background: var(--surface-alt);
      color: var(--muted);
      font-weight: 600;
      border-bottom: 1px solid var(--border);
      white-space: nowrap;
    }
    td {
      padding: 13px 14px;
      border-bottom: 1px solid var(--border);
      vertical-align: top;
    }
    tr:last-child td { border-bottom: none; }
    tr.row-malicious { background: rgba(239, 68, 68, 0.07); }
    tr.row-unknown { background: rgba(245, 158, 11, 0.05); }
    tr:hover { background: rgba(56, 189, 248, 0.06); }

    .badge {
      display: inline-block;
      padding: 4px 10px;
      border-radius: 999px;
      font-size: 0.8rem;
      font-weight: 700;
      white-space: nowrap;
    }
    .badge-malicious {
      background: var(--malicious-bg);
      color: #fca5a5;
      border: 1px solid rgba(239, 68, 68, 0.45);
    }
    .badge-unknown {
      background: var(--unknown-bg);
      color: #fcd34d;
      border: 1px solid rgba(245, 158, 11, 0.45);
    }
    .badge-normal {
      background: var(--normal-bg);
      color: #6ee7b7;
      border: 1px solid rgba(16, 185, 129, 0.45);
    }
    .proc-name {
      font-weight: 700;
      font-size: 0.96rem;
      color: #ffffff;
    }
    .proc-meta, .sig-signer, .net-text {
      color: var(--muted);
      font-size: 0.8rem;
      margin-top: 3px;
    }
    .purpose-text {
      color: var(--text);
      margin-bottom: 5px;
    }
    .reason-text {
      color: var(--muted);
      font-size: 0.82rem;
    }
    .path-text, .cmdline, .net-col-text {
      word-break: break-word;
      overflow-wrap: anywhere;
      font-size: 0.82rem;
      color: #cbd5e1;
      max-width: 260px;
    }
    .cmdline, .net-col-text {
      color: var(--muted);
    }
    .cmdline + .cmdline {
      margin-top: 6px;
    }
    .net-col {
      min-width: 140px;
      max-width: 240px;
    }
    code {
      font-family: Consolas, "Cascadia Code", monospace;
      font-size: 0.8rem;
    }
    .toggle-btn {
      display: inline-block;
      margin-left: 4px;
      padding: 1px 7px;
      font-size: 0.72rem;
      font-weight: 600;
      color: var(--accent);
      background: rgba(56, 189, 248, 0.12);
      border: 1px solid rgba(56, 189, 248, 0.35);
      border-radius: 4px;
      cursor: pointer;
      vertical-align: middle;
    }
    .toggle-btn:hover {
      background: rgba(56, 189, 248, 0.25);
    }
    .num-col {
      white-space: nowrap;
      text-align: right;
    }
    .empty-msg {
      text-align: center;
      padding: 32px;
      color: var(--muted);
      display: none;
    }
  </style>
</head>
<body>
  <div class="container">
    <header>
      <div>
        <h1>電腦執行程式安全掃描報告</h1>
        <div class="subtitle">主機名稱：<strong>$encHost</strong> &middot; 掃描使用者：<strong>$encUser</strong> &middot; 掃描時間：<strong>$encTime</strong></div>
      </div>
      <div class="subtitle">排序規則：惡意 &rarr; 不明 &rarr; 正常</div>
    </header>

    <section class="cards">
      <div class="card total">
        <div class="card-label">總掃描程式數</div>
        <div class="card-value">$totalCount</div>
      </div>
      <div class="card malicious">
        <div class="card-label">惡意程式</div>
        <div class="card-value">$maliciousCount</div>
      </div>
      <div class="card unknown">
        <div class="card-label">不明程式</div>
        <div class="card-value">$unknownCount</div>
      </div>
      <div class="card normal">
        <div class="card-label">正常程式</div>
        <div class="card-value">$normalCount</div>
      </div>
    </section>

    <div class="toolbar">
      <div class="filter-group">
        <button class="filter-btn active" onclick="setFilter('ALL', this)">全部 ($totalCount)</button>
        <button class="filter-btn" onclick="setFilter('惡意', this)">惡意 ($maliciousCount)</button>
        <button class="filter-btn" onclick="setFilter('不明', this)">不明 ($unknownCount)</button>
        <button class="filter-btn" onclick="setFilter('正常', this)">正常 ($normalCount)</button>
      </div>
      <input id="searchInput" class="search-box" type="text" placeholder="搜尋程式名稱、用途、路徑或簽署者..." oninput="applyFilters()" />
    </div>

    <div class="table-wrap">
      <table>
        <thead>
          <tr>
            <th>風險等級</th>
            <th>程式名稱 / PID</th>
            <th>程式用途與判斷依據</th>
            <th>數位簽章</th>
            <th>執行路徑</th>
            <th>命令列</th>
            <th style="text-align:right;">記憶體</th>
            <th>網路</th>
          </tr>
        </thead>
        <tbody id="procTableBody">
$($rowsBuilder.ToString())
        </tbody>
      </table>
      <div id="emptyMsg" class="empty-msg">沒有符合目前篩選條件的程式。</div>
    </div>
  </div>

  <script>
    let currentRiskFilter = 'ALL';

    function toggleExpand(btn) {
      const wrap = btn.closest('.trunc-wrap');
      if (!wrap) return;
      const shortEl = wrap.querySelector('.trunc-short');
      const fullEl = wrap.querySelector('.trunc-full');
      const isCollapsed = fullEl.style.display === 'none';
      if (isCollapsed) {
        shortEl.style.display = 'none';
        fullEl.style.display = 'inline';
        btn.textContent = '收合';
      } else {
        shortEl.style.display = 'inline';
        fullEl.style.display = 'none';
        btn.textContent = '展開';
      }
    }

    function setFilter(risk, btn) {
      currentRiskFilter = risk;
      document.querySelectorAll('.filter-btn').forEach(b => b.classList.remove('active'));
      if (btn) btn.classList.add('active');
      applyFilters();
    }

    function applyFilters() {
      const query = document.getElementById('searchInput').value.trim().toLowerCase();
      const rows = document.querySelectorAll('#procTableBody .proc-row');
      let visibleCount = 0;

      rows.forEach(row => {
        const risk = row.getAttribute('data-risk');
        const text = (row.textContent || row.innerText || '').toLowerCase();
        const matchesRisk = (currentRiskFilter === 'ALL' || risk === currentRiskFilter);
        const matchesQuery = (!query || text.includes(query));

        if (matchesRisk && matchesQuery) {
          row.style.display = '';
          visibleCount++;
        } else {
          row.style.display = 'none';
        }
      });

      document.getElementById('emptyMsg').style.display = visibleCount === 0 ? 'block' : 'none';
    }
  </script>
</body>
</html>
"@

    $parentDir = Split-Path -Path $OutputPath -Parent
    if (-not (Test-Path -LiteralPath $parentDir)) {
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    }

    [System.IO.File]::WriteAllText($OutputPath, $html, [System.Text.UTF8Encoding]::new($true))
}
