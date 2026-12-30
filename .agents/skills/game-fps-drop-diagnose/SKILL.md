---
name: game-fps-drop-diagnose
description: >-
  Diagnose sudden Windows game FPS drops and stuttering (e.g. normally smooth 60 FPS
  suddenly dropping below 30 FPS in the same dungeon/scene). Collects live GPU/VRAM
  telemetry, CPU throttling & clocks, power/battery state, RAM/pagefile pressure,
  Disk I/O latency, per-process CPU/GPU/VRAM/Disk consumers, Windows gaming settings,
  and recent TDR/thermal/hardware Event Logs, performs AI root-cause correlation, and
  generates an interactive HTML diagnostic report. Use when the user reports sudden
  game lag, stuttering, FPS drop (掉幀、卡頓、突然變卡、幀數不滿30), or asks to
  check why their game performance degraded.
---

# 遊戲突然掉幀與卡頓診斷 (Game FPS Drop Diagnose)

此 Skill 專為「**平常 60 FPS 很順暢（同一副本/場景正常），卻突然開始卡頓、幀數掉到不滿 30**」的即時診斷設計。透過 3 秒即時取樣收集 CPU/GPU/VRAM/記憶體/硬碟/供電/背景程式與 Windows 事件日誌，再由 AI 進行跨指標根因關聯分析，產出互動式 HTML 診斷報告與立即恢復建議。

## 執行步驟

### 步驟 1：即時收集系統與硬體效能快照
請在卡頓正在發生（或剛發生不久）時執行 [collect_fps_diagnostics.ps1](./scripts/collect_fps_diagnostics.ps1)，將診斷快照輸出至 `reports/fps_diagnostics.json`：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\game-fps-drop-diagnose\scripts\collect_fps_diagnostics.ps1 -SampleSeconds 3 -EventLookbackMinutes 60
```

> 若使用者提及特定遊戲名稱或程序名稱，可加上 `-GameProcess "<遊戲程序關鍵字>"`（例如 `-GameProcess "GenshinImpact"` 或 `-GameProcess "ffxiv"`）以於報告中標記該遊戲。

#### 沙盒／權限檢查（重要）
執行後請檢視輸出是否出現 `IsSandboxRestricted = True` 或「受限沙盒環境」警告：
- 在受限沙盒中，僅能取得 `nvidia-smi` 與 `powercfg`，而無法看到主機所有執行中程式、CIM 效能計數器與 Windows 事件日誌。
- 若偵測到受限，請以 `BypassSandbox: true` 重新執行同一收集指令（保持相同 `toolSummary`），或在無法授權時請使用者直接於本機 PowerShell 執行上述指令並回報完成。
- 若使用者額外需要讀取受保護的 ACPI 溫度感測器或受限系統日誌，可提示改以系統管理員 PowerShell 執行上述相同指令。

### 步驟 2：AI 跨指標根因分析與研判
讀取 `reports/fps_diagnostics.json`，必要時參考 [diagnostic_heuristics.md](./references/diagnostic_heuristics.md) 進行深度關聯判讀，重點交叉比對以下 6 大維度：

1. **過熱降頻與供電異常**（筆電從 60 掉到 <30 的頭號元凶）：
   - 檢查 `Power.PowerLineStatus`（是否拔電/變壓器鬆脫）、`Power.SchemeType`（省電模式）。
   - 檢查 `NvidiaGpus[].ThrottleReasons`（`HwThermalSlowdown`、`SwThermalSlowdown`、`HwPowerBrakeSlowdown`、`HwSlowdown`）、`TemperatureC`、`GraphicsClockMHz / MaxGraphicsClockMHz`、`PState`。
   - 檢查 `Cpu.ProcessorPerfPercent`（若負載下低於 65%，代表 CPU 溫控/BD PROCHOT/功耗降頻）。
2. **VRAM 爆顯存與共用記憶體溢出**（4GB / 6GB 顯卡極常見）：
   - 檢查 `NvidiaGpus[].VramUsedPercent` 是否 ≥ 85–90%，同時比對 `GpuAdapterMemory[].SharedUsageMB` 與 `TopProcesses.ByGpu` 中哪些背景程式（瀏覽器、動態桌布、Discord、錄影軟體）佔用了額外 VRAM。
3. **顯卡驅動重置 (TDR) 或內顯切換**：
   - 檢查 `RecentEvents.Items` 是否有 `Display 4101`、`nvlddmkm`、`amdkmdag`、`LiveKernelEvent 141/117` 或 `Kernel-Processor-Power 37`。
   - 檢查 `TopProcesses.ByGpu` 與 `VideoControllers` 確認更新率是否誤降至 30Hz/48Hz，或遊戲誤跑在內顯 (iGPU)。
4. **背景程式搶佔資源**：
   - 檢查 `TopProcesses.ActiveCulprits`、`ByCpu`、`ByDiskIo`、`ByGpu`，找出當下正在吃 CPU/GPU/磁碟的 Windows Update (`TiWorker`)、Defender (`MsMpEng`)、搜尋索引、遊戲啟動器下載、瀏覽器硬體加速或錄影覆蓋層。
5. **記憶體不足與硬碟 I/O 塞車**：
   - 檢查 `Memory.RamUsedPercent`、`AvailableRamMB`、`AvgPageReadsPerSec`（硬分頁錯誤飆高會導致嚴重掉幀）。
   - 檢查 `DiskPerformance` 忙碌率與讀寫延遲（ms）及 `LogicalDisks` 剩餘空間是否低於 10%。
6. **寫回 AI 綜合分析**：
   - 將研判結果更新至 `reports/fps_diagnostics.json` 的 `AiAnalysis` 欄位（`Summary`、`LikelyRootCauses`、`ImmediateActions`、`LongTermTips`）；若 AI 發現跨指標關聯異常，亦可補充或調整 `Findings` 陣列中的 `Severity`（`"高"`、`"中"`、`"正常"`）。

### 步驟 3：產生 HTML 診斷報告與通知
執行 [generate_fps_report.ps1](./scripts/generate_fps_report.ps1) 產出依 **「高風險」→「警告」→「正常」** 排列的互動式 HTML 報告：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\game-fps-drop-diagnose\scripts\generate_fps_report.ps1 -OpenReport
```

> 若於無桌面環境或自動化測試中執行，可加上 `-NoDesktopNotify` 並省略 `-OpenReport`。

### 步驟 4：向使用者簡明回報結果
在回覆中以繁體中文清楚條列：
1. **最可能造成掉幀的原因**（依可能性排序，附上關鍵佐證數據，例如 GPU 溫度/降頻旗標、VRAM 使用率、CPU 效能百分比、背景高耗用程式或事件 ID）。
2. **現在就能做的立即恢復步驟**（例如重新插拔變壓器、關閉特定吃顯存/CPU 的背景程式、`Win+Ctrl+Shift+B` 重置顯卡驅動、改善散熱檔位）。
3. **長期預防建議**（針對本次環境特徵，如 4GB VRAM 顯卡設定、關閉 Game DVR 背景錄影、定期重啟避開快速啟動等）。
4. **互動式 HTML 報告連結**：提供 `reports/latest_fps_report.html` 與當次時間戳記報告的可點擊連結。
