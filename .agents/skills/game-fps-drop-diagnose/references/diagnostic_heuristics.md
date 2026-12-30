# 遊戲突然從 60 FPS 掉至 <30 FPS 診斷判讀參考 (Diagnostic Heuristics)

當遊戲平常在同一副本／場景皆能穩定 60 FPS，卻「突然」出現卡頓與不滿 30 FPS 的現象時，幾乎必定屬於 **動態狀態轉變**（而非硬體規格原本就不夠）。以下整理各類常見的跨指標特徵，協助 AI 進行精準根因歸納。

---

## 1. 過熱降頻與供電保護（筆電最常見）

### 典型訊號組合
- **NVIDIA `ThrottleReasons` 含以下旗標**：
  - `HwThermalSlowdown (0x40)` / `SwThermalSlowdown (0x20)`：GPU 撞到溫控牆（筆電常見 86–87°C），時脈大幅下砍。
  - `HwPowerBrakeSlowdown (0x80)` / `HwSlowdown (0x08)`：變壓器鬆脫、PD 供電不足、或 VRM 過熱觸發供電保護（此時常伴隨 `PowerDrawW` 驟降到 15–30W 與低時脈）。
- **CPU 降頻（BD PROCHOT / 溫控 / 供電上限）**：
  - `Cpu.ProcessorPerfPercent < 65%` 且 `Cpu.CpuLoadPercent >= 25%`，或 `LiveFrequencyMHz` 鎖死在 400–800 MHz（俗稱鎖 0.4GHz / 0.8GHz 災情）。
  - Windows 事件出現 `Microsoft-Windows-Kernel-Processor-Power` Event ID `37`（韌體限制處理器速度）。
- **供電切換**：
  - `Power.PowerLineStatus == "Offline"`，或 `RecentEvents` 出現 `Kernel-Power` Event ID `105`（AC/DC 供電狀態切換）。
  - 筆電拔電會同時觸發 NVIDIA Battery Boost（預設鎖 30 FPS！）與 CPU/GPU 功耗限縮。

### 常見處置
- 立即檢查變壓器插頭、延長線與筆電 DC 接孔；必要時拔掉重新插緊。
- 確認筆電控制中心（Armoury Crate / Vantage / PredatorSense / OMEN Gaming Hub / MSI Center）未切至「靜音/省電」模式。
- 清理散熱風口灰塵、墊高筆電底部、開啟強力散熱風扇；若長時間 86°C+ 建議重塗散熱膏。

---

## 2. VRAM 爆顯存與共用記憶體溢出（4GB / 6GB 顯卡極高發）

### 典型訊號組合
- `NvidiaGpus[].VramUsedPercent >= 88%`（例如 4096 MiB 顯卡用到 3600–4000+ MiB），同時 `GpuAdapterMemory[].SharedUsageMB` 明顯升高（例如 > 512–1500 MB）。
- `TopProcesses.ByGpu` 顯示遊戲本身吃大量專用 VRAM，**同時**背景的 `chrome.exe`、`msedge.exe`、`Discord.exe`、`wallpaper64.exe`、`NVIDIA Share`、`GameBar` 等各自吃掉 200–1000 MB VRAM。
- **為什麼同一副本平常沒事、突然變卡？**
  - 長時間遊玩後的貼圖快取累積（VRAM 洩漏）或背景剛好開了瀏覽器影片／直播／Discord 畫面分享，把最後幾百 MB VRAM 撐爆，導致貼圖被迫透過 PCIe 改讀主記憶體，FPS 瞬間腰斬到 15–25。

### 常見處置
- 關閉背景瀏覽器分頁、動態桌布（Wallpaper Engine）、Discord 硬體加速、GeForce Experience 即時重播與 Windows Game DVR 背景錄影。
- 遊戲內調降一級「材質品質 (Texture Quality)」、「陰影」或關閉高耗顯存特效，或重開遊戲釋放累積的 VRAM。

---

## 3. 顯卡驅動重置 (TDR) / 卡在低 P-State / 螢幕更新率異常

### 典型訊號組合
- `RecentEvents` 出現 `Display` Event ID `4101`、`nvlddmkm`、`amdkmdag`、`LiveKernelEvent 141 / 117`。
- TDR 發生後，顯卡偶爾會卡在低功耗狀態（`PState = P8/P5` 或 `ClockPercentOfMax <= 45%` 卻有高 GPU 使用率）。
- `VideoControllers[].CurrentRefreshRate < 55`（例如外接螢幕熱插拔或筆電切電後變成 30Hz/48Hz，搭配 V-Sync 直接鎖 30 FPS）。
- 雙顯卡筆電（Optimus）：遊戲視窗切換（Alt+Tab）後偶爾出現 DWM 合成器異常或誤用內顯 (iGPU)。

### 常見處置
- 立刻按 **`Win + Ctrl + Shift + B`** 重新啟動顯示驅動程式，或切換遊戲的「全螢幕 ↔ 無邊框視窗化」。
- 檢查 Windows 顯示設定的螢幕更新率是否仍為最高值（60/120/144Hz）。
- 若反覆出現 TDR 4101，建議使用 DDU 乾淨重裝穩定版顯卡驅動，並測試調整 HAGS 或 MPO 設定。

---

## 4. 背景程式突然搶佔 CPU / GPU / 硬碟

### 典型訊號組合
- `TopProcesses.ActiveCulprits` 中出現非遊戲程式消耗高 CPU（≥ 15%）、高 GPU（≥ 10%）或高磁碟 I/O（≥ 20 MB/s）：
  - **Windows Update** (`TiWorker.exe`、`TrustedInstaller.exe`、`MoUsoCoreWorker.exe`)：常在遊玩途中無預警啟動，吃光 CPU 與磁碟。
  - **Windows Defender** (`MsMpEng.exe`)：即時掃描遊戲快取目錄或排程全機掃描。
  - **遊戲啟動器** (`steam.exe`、`EpicGamesLauncher.exe`、`Battle.net.exe`)：背景自動下載其他遊戲更新或編譯著色器。
  - **錄影／直播／覆蓋層** (`obs64.exe`、`NVIDIA Share`、`GameBar`、`Overwolf`)：佔用 GPU Video Encode/3D 引擎。
  - **惡意程式／偷跑挖礦程式**：若發現未知程序長時間吃高 CPU 或 GPU（尤其在遊戲最小化時 GPU 仍滿載），建議進一步執行 `process-security-scan` 進行安全掃描！

---

## 5. 記憶體不足、硬分頁錯誤與磁碟 I/O 瓶頸

### 典型訊號組合
- `Memory.RamUsedPercent >= 88%` 或 `AvailableRamMB < 1536 MB`，且 `AvgPageReadsPerSec >= 200`：代表系統不斷把遊戲或系統資料從硬碟分頁檔讀回，會造成嚴重掉幀與凍結。
- `DiskPerformance` 顯示 `AvgPercentDiskTime >= 80%` 或讀寫延遲 > 30ms，或 `LogicalDisks` 剩餘空間 < 10%（SSD SLC Cache 耗盡）。
- `RecentEvents` 出現 `disk` (7/11/51/153) 或 `stornvme` (129) 逾時事件：SSD 過熱降速或接觸／健康度異常。

---

## 6. 事後補測（卡頓已結束時）的判讀策略

如果使用者是在**卡頓剛結束後**才呼叫本 Skill，即時 CPU/GPU 溫度可能已回落，此時應優先檢查「**會留下痕跡的證據**」：
1. `RecentEvents.Items`（過去 60 分鐘內的 TDR 4101、Kernel-Processor-Power 37、Kernel-Power 105、Disk 153、Application Hang 1002）。
2. `OS.UptimeHours`（是否因快速啟動連續數天未重啟）。
3. `Memory.Pagefiles[].PeakUsageMB`（歷史峰值分頁檔使用量是否異常偏高）。
4. `NvidiaGpus[].VramTotalMB` 與目前常駐背景程式（瀏覽器、桌布、錄影、Game DVR）是否已先佔去大量顯存與記憶體。
5. 提醒使用者：**下次卡頓正在發生的當下，直接切出來（或雙螢幕）立刻跑一次本 Skill**，即可精準捕捉當下數秒內的真實溫度、降頻旗標與搶資源元凶。
