# 電腦執行程式安全掃描 Skill (`process-security-scan`)

本專案為 Windows 電腦執行程式安全掃描的 Agent Skills（包含主掃描技能 `process-security-scan` 與提權引導技能 `process-security-scan-admin`），結合 PowerShell 系統資訊收集引擎、內建處理程序知識庫與 AI 安全分析流程，協助偵測目前系統中是否存在「惡意」或「不明」程式，為每隻程式提供繁體中文用途說明，並產生互動式 HTML 安全報告與通知。

## 功能特色

- **規則引擎 + AI 二階段分析**：
  1. **資料收集與初篩**：自動收集執行中程式、數位簽章、檔案版本中繼資料、執行路徑、命令列參數與 TCP 網路連線狀態，輸出至 `reports/collected_processes.json`。
  2. **AI 安全覆核與用途補充**：由 AI Agent 檢視被初篩為「惡意」或「不明」的程式，依據路徑、命令列、簽署者與連線行為排除常見合法軟體誤判（或提升可疑程式風險等級），並補充具體的繁體中文用途說明。
- **嚴格三級風險分類與排序**：報告依照 **「惡意」 → 「不明」 → 「正常」** 排列：
  - **惡意**：符合已知惡意工具名稱、系統核心程序路徑偽裝（例如非 `C:\Windows\System32` 的 `svchost.exe`）、數位簽章遭竄改 (`HashMismatch`)、包含可疑 Base64 / 遠端下載 / 挖礦命令列特徵，或位於暫存 / 公用目錄的未簽署程式。
  - **不明**：無數位簽章且未收錄於已知安全清單之程式、無法取得路徑之程式，或位於非標準目錄的未知發行者程式。
  - **正常**：Windows 系統核心程序、具備受信任發行者有效數位簽章之程式，或位於標準安裝目錄之已知安全程式。
- **互動式 HTML 安全報告**：產生自包含的 HTML 報告（支援風險等級篩選與關鍵字搜尋），儲存於 `reports/latest_report.html` 與帶有時間戳記的歷史報告檔。
- **即時摘要與桌面通知**：於終端機輸出分類統計與警告清單，並可發送 Windows 桌面通知氣泡提醒使用者。
- **零額外執行環境相依**：底層收集與報告產生腳本完全使用 Windows 內建 PowerShell 實作。

## 目錄結構

- `.agents/skills/process-security-scan/SKILL.md`：主掃描 Skill 定義檔與 AI 安全分析步驟指引
- `.agents/skills/process-security-scan/scripts/collect_processes.ps1`：收集執行中程式與初篩的 PowerShell 腳本
- `.agents/skills/process-security-scan/scripts/generate_html.ps1`：依據審核後的 JSON 產生 HTML 報告與通知的 PowerShell 腳本
- `.agents/skills/process-security-scan-admin/SKILL.md`：引導使用者以系統管理員權限執行程序收集並銜接報告分析的輔助 Skill
- `src/Classifier.ps1`：程序資訊收集、簽章驗證、網路連線查詢與規則分類引擎
- `src/HtmlReport.ps1`：互動式 HTML 報告產生器
- `src/Notifier.ps1`：終端機摘要與 Windows 桌面通知模組
- `knowledge/process_db.json`：已知程序用途知識庫、受信任發行者清單與惡意特徵規則
- `reports/`：存放掃描資料 JSON (`collected_processes.json`) 與產出的 HTML 報告 (`latest_report.html`、`scan_report_*.html`)

## 使用方式

### 方式一：透過 AI Agent 呼叫 Skill（推薦）

在支援 Agent Skills 的環境中，直接提出相關需求即可自動觸發對應 Skill：
- **一般掃描 (`process-security-scan`)**：
  - 「幫我掃描目前電腦執行中的程式，看看有沒有可疑或惡意程式」
  - 「分析現在跑在電腦上的程式各是什麼用途，並產生安全報告」
- **系統管理員權限掃描 (`process-security-scan-admin`)**：
  - 「請使用系統管理員權限執行 process-security-scan」
  - Agent 會先提示您如何開啟系統管理員 PowerShell 執行 `collect_processes.ps1`，待您回報完成後再自動接手進行 AI 複核與 HTML 報告產生。

Agent 會自動依序執行收集腳本（或引導您完成提權收集）、分析 `reports/collected_processes.json` 中的可疑項目與用途說明，最後產出報告並回報結果。

### 方式二：手動執行 Skill 腳本

若需單獨測試或除錯 Skill 流程，可依序執行以下步驟：

1. **收集目前執行中的程式並進行初篩**
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\process-security-scan\scripts\collect_processes.ps1 -IncludeCommandLine
   ```
   執行後會將結果輸出至 `reports/collected_processes.json`。

2. **檢視或調整 `reports/collected_processes.json`**
   可依需要調整各筆項目的 `RiskLevel`（僅限 `"惡意"`、`"不明"`、`"正常"`）、`Purpose` 與 `Reason`。

3. **產生 HTML 報告與通知**
   ```powershell
   # 產生報告、發送桌面通知並自動開啟報告
   powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\process-security-scan\scripts\generate_html.ps1 -OpenReport

   # 僅產生報告，略過桌面氣泡通知
   powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\process-security-scan\scripts\generate_html.ps1 -NoDesktopNotify
   ```

> **權限與環境提示**：
> - 若在受限沙盒環境或一般權限下執行，部分系統與背景程序可能無法透過 `Win32_Process` (CIM) 取得完整 `CommandLine`、執行路徑或網路連線資訊；可透過 `process-security-scan-admin` 指引於本機 **系統管理員身分 PowerShell** 執行收集腳本，以獲得最完整的掃描資料。
> - 即使在系統管理員權限下，受 Windows **Protected Process Light (PPL)** 或 **虛擬化型安全性 (VBS)** 隔離保護的核心／防毒程序（如 `MsMpEng.exe`、`Secure System`、`LsaIso.exe`、`NgcIso.exe` 等）仍會保護其執行檔路徑不被 CIM 讀取，屬於正常作業系統防護行為。
