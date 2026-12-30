# Windows 系統診斷與安全分析 Skills (`antigravity-win-skills`)

本專案收錄多個 Windows 專用的 Agent Skills，完全基於 Windows 內建 PowerShell 實作（零額外執行環境相依），結合自動化資料收集、AI 深度研判與互動式 HTML 報告：

1. **`process-security-scan`（含提權引導 `process-security-scan-admin`）**：掃描目前執行中程式，結合數位簽章、路徑、命令列、網路連線與 AI 分析，依「惡意 → 不明 → 正常」產出安全報告。
2. **`game-fps-drop-diagnose`**：針對「平常 60 FPS 很順暢（同一副本／場景正常），卻突然卡頓、幀數掉到不滿 30」的即時診斷工具，收集 GPU/VRAM 降頻與溫度、CPU 降頻、供電模式、記憶體分頁壓力、磁碟延遲、背景搶資源程式與近期系統事件（TDR / 韌體限頻 / 磁碟逾時），再由 AI 關聯分析根因並產出互動式 HTML 診斷報告。

---

## Skill 1：電腦執行程式安全掃描 (`process-security-scan`)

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
- `.agents/skills/game-fps-drop-diagnose/SKILL.md`：遊戲突然掉幀與卡頓診斷 Skill 定義檔與 AI 分析步驟指引
- `.agents/skills/game-fps-drop-diagnose/scripts/collect_fps_diagnostics.ps1`：即時取樣 GPU/CPU/VRAM/RAM/磁碟/供電/事件日誌的診斷腳本
- `.agents/skills/game-fps-drop-diagnose/scripts/generate_fps_report.ps1`：產生遊戲掉幀互動式 HTML 診斷報告與通知的腳本
- `.agents/skills/game-fps-drop-diagnose/references/diagnostic_heuristics.md`：跨指標掉幀根因判讀參考手冊
- `src/Classifier.ps1`：程序資訊收集、簽章驗證、網路連線查詢與規則分類引擎
- `src/HtmlReport.ps1`：安全掃描互動式 HTML 報告產生器
- `src/Notifier.ps1`：終端機摘要與 Windows 桌面通知模組
- `src/FpsDiagnostics.ps1`：遊戲掉幀多維度即時效能取樣與異常規則引擎
- `src/FpsHtmlReport.ps1`：遊戲掉幀互動式 HTML 診斷報告產生器
- `knowledge/process_db.json`：已知程序用途知識庫、受信任發行者清單與惡意特徵規則
- `reports/`：存放掃描資料 JSON (`collected_processes.json`、`fps_diagnostics.json`) 與產出的 HTML 報告 (`latest_report.html`、`latest_fps_report.html` 等)

## 使用方式

### 方式一：透過 AI Agent 呼叫 Skill（推薦）

在支援 Agent Skills 的環境中，直接提出相關需求即可自動觸發對應 Skill：
- **一般掃描 (`process-security-scan`)**：
  - 「幫我掃描目前電腦執行中的程式，看看有沒有可疑或惡意程式」
  - 「分析現在跑在電腦上的程式各是什麼用途，並產生安全報告」
- **系統管理員權限掃描 (`process-security-scan-admin`)**：
  - 「請使用系統管理員權限執行 process-security-scan」
  - Agent 會先提示您如何開啟系統管理員 PowerShell 執行 `collect_processes.ps1`，待您回報完成後再自動接手進行 AI 複核與 HTML 報告產生。
- **遊戲突然掉幀診斷 (`game-fps-drop-diagnose`)**：
  - 「我現在玩遊戲突然從 60 幀掉到不滿 30，幫我檢查原因」
  - 「打副本突然卡頓掉幀，幫我診斷系統和顯卡狀態」
  - Agent 會執行 3 秒即時取樣收集 GPU 溫度／降頻原因／VRAM、CPU 降頻、電源狀態、高耗用背景程式、記憶體與磁碟延遲以及近期事件日誌，完成 AI 關聯研判後產出 `reports/latest_fps_report.html`。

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

#### 遊戲掉幀診斷 (`game-fps-drop-diagnose`)

```powershell
# 1. 即時收集 3 秒系統與顯卡效能快照（可選加 -GameProcess "遊戲程序名"）
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\game-fps-drop-diagnose\scripts\collect_fps_diagnostics.ps1 -SampleSeconds 3 -EventLookbackMinutes 60

# 2. 產生互動式 HTML 診斷報告並自動開啟
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\game-fps-drop-diagnose\scripts\generate_fps_report.ps1 -OpenReport
```

> **權限與環境提示**：
> - 若在受限沙盒環境或一般權限下執行，部分系統與背景程序可能無法透過 `Win32_Process` (CIM) 取得完整 `CommandLine`、執行路徑或網路連線資訊；可透過 `process-security-scan-admin` 指引於本機 **系統管理員身分 PowerShell** 執行收集腳本，以獲得最完整的掃描資料。
> - 即使在系統管理員權限下，受 Windows **Protected Process Light (PPL)** 或 **虛擬化型安全性 (VBS)** 隔離保護的核心／防毒程序（如 `MsMpEng.exe`、`Secure System`、`LsaIso.exe`、`NgcIso.exe` 等）仍會保護其執行檔路徑不被 CIM 讀取，屬於正常作業系統防護行為。
