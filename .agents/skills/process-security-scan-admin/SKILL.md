---
name: process-security-scan-admin
description: >-
  Guide and prompt the user on how to run process-security-scan with Windows
  Administrator privileges when elevated access is requested or needed to collect
  complete process paths and command lines, then verify the output and hand off
  to process-security-scan for analysis and HTML reporting. Use when the user asks
  to run process-security-scan as Administrator (系統管理員權限), asks how to elevate
  the scan, or when non-elevated execution leaves CommandLine fields inaccessible.
---

# 以系統管理員權限執行程式安全掃描 (Process Security Scan - Admin Guide)

當使用者要求「以系統管理員權限執行 `process-security-scan`」、詢問如何提權執行掃描，或在一般權限下無法讀取完整程序 `CommandLine`／受保護系統服務資訊時，使用此 Skill 引導使用者完成本機提權收集，並於完成後銜接 [process-security-scan](../process-security-scan/SKILL.md) 產出安全報告。

## 為什麼需要由使用者手動提權

- 代理程式的命令執行環境以一般使用者權限（`Medium Mandatory Level`、`IsAdmin=False`）運作，且無法在工作階段內透過 `Start-Process -Verb RunAs` 自動發起 UAC 提權。
- 若僅在一般權限執行，大量系統／背景程序將無法取得 `CommandLine`，導致初篩時被大量歸類為「不明」。
- 因此需由使用者於本機開啟 **系統管理員身分 PowerShell** 執行步驟 1 的收集腳本，再由代理程式接手後續 AI 安全分析與報告產生。

---

## 執行步驟

### 步驟 1：提示使用者開啟系統管理員 PowerShell 並執行收集腳本

請在回覆中提供以下清楚、可直接複製執行的操作步驟給使用者（不要嘗試自動繞過 UAC）：

1. **開啟具有系統管理員權限的 PowerShell**：
   - 方法 A：按下 `Win + X`，選擇 **「終端機 (系統管理員)」** 或 **「Windows PowerShell (系統管理員)」**。
   - 方法 B：在 Windows「開始」功能表搜尋 `PowerShell`，對其按右鍵並選擇 **「以系統管理員身分執行」**，於 UAC 提示視窗點選「是」。

2. **切換至專案目錄並執行程序收集腳本**（回覆使用者時請將 `<專案根目錄>` 替換為目前工作區的實際路徑）：
   ```powershell
   cd <專案根目錄>
   powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\process-security-scan\scripts\collect_processes.ps1 -IncludeCommandLine
   ```

3. **確認執行輸出**：
   成功執行後會輸出類似以下訊息，並將完整資料寫入 `reports/collected_processes.json`：
   ```text
   已收集 <總數> 隻執行中程式 (初篩：惡意 <數量> / 不明 <數量> / 正常 <數量>)
   JSON 已輸出至: <專案根目錄>\reports\collected_processes.json
   ```

4. **請使用者回覆確認**：
   請使用者在執行完成後回覆通知（可一併貼上執行輸出），以便接續進行 AI 複核與 HTML 報告產生。

> **常見說明（Windows PPL / VBS 受保護程序）**：
> 即使在系統管理員權限下，少數受 Windows **Protected Process Light (PPL)** 或 **虛擬化型安全性 (VBS)** 隔離保護的核心／防毒程序（例如 `MsMpEng.exe`、`Secure System`、`LsaIso.exe`、`NgcIso.exe`、`csrss.exe`、`smss.exe`、`services.exe` 等）仍會保護其執行檔路徑不被 CIM 讀取（顯示為 `無法取得`），此為 Windows 正常安全保護機制，並非提權失敗。

---

### 步驟 2：驗證收集結果已更新

當使用者回覆已完成系統管理員執行後，檢查 [collected_processes.json](../../../reports/collected_processes.json) 的修改時間與內容，確認已為最新收集結果（可檢視總筆數與 `CommandLine` 覆蓋情況）：

```powershell
$p = Get-Item ".\reports\collected_processes.json"
$d = [System.IO.File]::ReadAllText($p.FullName, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
Write-Host ("LastWriteTime=$($p.LastWriteTime) | Total=$($d.Count)")
```

---

### 步驟 3：銜接 `process-security-scan` 完成分析與報告

驗證收集檔案已更新後，讀取並依循 [process-security-scan](../process-security-scan/SKILL.md) 的 **步驟 2 ～ 步驟 4** 完成作業：

1. **AI 安全分析與用途補充**：審查所有標記為 `惡意` 或 `不明` 的項目（區分未簽章合法軟體、PPL/VBS 受保護核心程序與真正可疑行為），必要時更新 `reports/collected_processes.json` 的 `RiskLevel`、`SortOrder`、`Category`、`Purpose` 與 `Reason`。
2. **產生 HTML 報告**：執行 `generate_html.ps1 -OpenReport` 依 **惡意 → 不明 → 正常** 輸出報告。
3. **回報結果**：列出總數與各風險分類數量、條列所有 `惡意`／`不明` 程序（含名稱、PID、用途說明與風險原因），並附上 `reports/latest_report.html` 與當次時間戳記報告的可點擊連結。
