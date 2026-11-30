---
name: process-security-scan
description: >-
  Scan all currently running Windows processes, analyze and classify each program
  into Malicious (惡意), Unknown (不明), or Normal (正常) with purpose descriptions,
  notify the user, and generate a sorted HTML security report.
  Use when the user asks to scan running processes, check for suspicious/malicious
  programs, explain what each running program does, or generate a process security HTML report.
---

# 電腦執行程式安全掃描 (Process Security Scan)

此 Skill 用於取得目前電腦中所有執行中的程式，結合規則引擎與 AI 安全分析協助判斷風險等級與程式用途，並產生嚴格依照 **「惡意」→「不明」→「正常」** 排列的 HTML 安全報告與通知使用者。

## 執行步驟

### 步驟 1：收集目前執行中的程式
執行 [collect_processes.ps1](./scripts/collect_processes.ps1) 以收集所有執行中程序、數位簽章、檔案版本資訊、執行路徑、命令列與 TCP 網路連線狀態，並輸出初篩結果至 `reports/collected_processes.json`：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\process-security-scan\scripts\collect_processes.ps1 -IncludeCommandLine
```

> **注意**：若在受限沙盒環境中執行導致 `Win32_Process` (CIM) 無法存取而僅回傳少數程序，請提示使用者或依規則處理（如需完整掃描本機所有使用者與系統程序，須具備本機存取權限）。

### 步驟 2：讀取資料並協助判斷（AI 安全分析）
讀取 `reports/collected_processes.json`，重點檢視以下項目並協助補充判斷：
1. **所有標記為 `惡意` 或 `不明` 的程式**：
   - 檢查其 `Name`、`ExecutablePath`、`CommandLine`、`SignatureStatus`、`Signer` 與 `Network` 連線。
   - 判斷是否為常見合法軟體（例如開發工具、遊戲平台、驅動程式輔助工具）卻因未簽章或位於使用者目錄而被初篩為 `不明`；或是存在偽裝路徑、可疑命令列參數、異常對外連線而應提升為 `惡意`。
2. **用途說明 (`Purpose`) 補充**：
   - 若 `Purpose` 僅為通用描述（例如「未收錄於內建知識庫且缺乏完整產品說明的執行程式」），請根據程式名稱、路徑與簽署者補充具體、易懂的繁體中文用途說明。
3. 若有調整分類或補充用途說明，請直接更新 `reports/collected_processes.json` 中對應項目的 `RiskLevel`（僅限 `"惡意"`、`"不明"`、`"正常"`）、`Purpose` 與 `Reason`。

### 步驟 3：產生 HTML 報告並通知使用者
執行 [generate_html.ps1](./scripts/generate_html.ps1)，將審核後的 `reports/collected_processes.json` 嚴格依照 **「惡意」→「不明」→「正常」** 排序後產生 HTML 報告並發送通知：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\process-security-scan\scripts\generate_html.ps1 -OpenReport
```

> 若於無桌面環境或自動化測試中執行，可改用 `-NoDesktopNotify` 略過桌面氣泡通知，並視需求省略 `-OpenReport`。

### 步驟 4：向使用者回報結果
1. 列出總掃描程式數，以及 **惡意**、**不明**、**正常** 各別數量。
2. 若發現任何 **惡意** 或 **不明** 程式，直接在回覆中條列其程式名稱、PID、用途推測與風險原因提醒使用者注意。
3. 提供可點擊的 HTML 報告連結（`reports/latest_report.html` 與當次時間戳記報告路徑）。
