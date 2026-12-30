#requires -Version 5.1

function Test-IsAdministrator {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Convert-NvidiaThrottleMask {
    param([string]$HexMask)

    $reasons = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($HexMask)) {
        return @()
    }

    $trimmed = $HexMask.Trim()
    if ($trimmed -eq "[N/A]" -or $trimmed -eq "Not Active") {
        return @()
    }

    try {
        $val = [Convert]::ToUInt64($trimmed, 16)
    } catch {
        return @($trimmed)
    }

    $flags = @(
        @{ Bit = [uint64]0x0001; Label = "GpuIdle (GPU 閒置)" },
        @{ Bit = [uint64]0x0002; Label = "ApplicationsClocksSetting (應用程式時脈限制)" },
        @{ Bit = [uint64]0x0004; Label = "SwPowerCap (軟體功耗上限)" },
        @{ Bit = [uint64]0x0008; Label = "HwSlowdown (硬體降頻：過熱或供電不足)" },
        @{ Bit = [uint64]0x0010; Label = "SyncBoost (同步加速限制)" },
        @{ Bit = [uint64]0x0020; Label = "SwThermalSlowdown (軟體過熱降頻)" },
        @{ Bit = [uint64]0x0040; Label = "HwThermalSlowdown (硬體過熱降頻)" },
        @{ Bit = [uint64]0x0080; Label = "HwPowerBrakeSlowdown (硬體供電保護降頻：變壓器瓦數不足或拔電)" },
        @{ Bit = [uint64]0x0100; Label = "DisplayClockSetting (顯示時脈設定限制)" }
    )

    foreach ($entry in $flags) {
        if (($val -band $entry.Bit) -ne 0) {
            $reasons.Add($entry.Label)
        }
    }

    return ,([string[]]@($reasons))
}

function Parse-NumericValue {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $clean = $Text.Trim()
    if ($clean -match '^\[?N/?A\]?$' -or $clean -match 'Not Supported') { return $null }
    if ($clean -match '(-?\d+(?:\.\d+)?)') {
        try {
            return [double]$Matches[1]
        } catch {
            return $null
        }
    }
    return $null
}

function Get-PowerAndBatteryInfo {
    $result = [ordered]@{
        ActiveSchemeGuid   = ""
        ActiveSchemeName   = "無法取得"
        SchemeType         = "Unknown"
        IsLaptopOrBattery  = $false
        PowerLineStatus    = "Unknown"
        BatteryPercent     = $null
        BatteryStatus      = ""
        BatterySaverActive = $false
        Notes              = @()
    }

    # 1. powercfg /getactivescheme
    try {
        $rawScheme = (& powercfg /getactivescheme 2>$null) -join " "
        if ($rawScheme -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*\(([^)]+)\)') {
            $result.ActiveSchemeGuid = $Matches[1].ToLowerInvariant()
            $result.ActiveSchemeName = $Matches[2].Trim()
        } elseif (-not [string]::IsNullOrWhiteSpace($rawScheme)) {
            $result.ActiveSchemeName = $rawScheme.Trim()
        }

        switch ($result.ActiveSchemeGuid) {
            "a1841308-3541-4fab-bc81-f71556f20b4a" { $result.SchemeType = "PowerSaver" }
            "381b4222-f694-41f0-9685-ff5bb260df2e" { $result.SchemeType = "Balanced" }
            "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c" { $result.SchemeType = "HighPerformance" }
            "e9a42b02-d5df-448d-aa00-03f14749eb61" { $result.SchemeType = "UltimatePerformance" }
            default {
                if ($result.ActiveSchemeName -match '省電|Power\s*Saver') {
                    $result.SchemeType = "PowerSaver"
                } elseif ($result.ActiveSchemeName -match '高效能|卓越|High\s*Performance|Ultimate|Turbo|Performance') {
                    $result.SchemeType = "HighPerformance"
                } elseif ($result.ActiveSchemeName -match '平衡|Balanced') {
                    $result.SchemeType = "Balanced"
                }
            }
        }
    } catch {
        $result.Notes += "無法執行 powercfg 查詢電源配置：$($_.Exception.Message)"
    }

    # 2. SystemInformation.PowerStatus (works without CIM in many sessions)
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $ps = [System.Windows.Forms.SystemInformation]::PowerStatus
        if ($null -ne $ps) {
            $result.PowerLineStatus = [string]$ps.PowerLineStatus
            $chargeStatus = [string]$ps.BatteryChargeStatus
            $result.BatteryStatus = $chargeStatus
            if ($chargeStatus -notmatch 'NoSystemBattery') {
                $result.IsLaptopOrBattery = $true
                if ($ps.BatteryLifePercent -ge 0 -and $ps.BatteryLifePercent -le 1) {
                    $result.BatteryPercent = [math]::Round($ps.BatteryLifePercent * 100, 1)
                }
            }
        }
    } catch {
        # Fallback to Win32_Battery below
    }

    # 3. Win32_Battery (supplementary / fallback)
    try {
        $batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop)
        if ($batteries.Count -gt 0) {
            $b = $batteries[0]
            $result.IsLaptopOrBattery = $true
            if ($null -eq $result.BatteryPercent -and $null -ne $b.EstimatedChargeRemaining) {
                $result.BatteryPercent = [double]$b.EstimatedChargeRemaining
            }
            # BatteryStatus: 1=Discharging, 2=AC connected, 6-9=Charging
            if ($result.PowerLineStatus -eq "Unknown") {
                if ($b.BatteryStatus -eq 1) {
                    $result.PowerLineStatus = "Offline"
                } elseif ($b.BatteryStatus -in @(2, 6, 7, 8, 9)) {
                    $result.PowerLineStatus = "Online"
                }
            }
        }
    } catch {
        # Desktop or CIM unavailable
    }

    # 4. Windows Energy Saver / Battery Saver state
    try {
        $pwrOverlay = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes" -ErrorAction SilentlyContinue
        if ($null -ne $pwrOverlay -and $pwrOverlay.PSObject.Properties["ActiveOverlayAcPowerScheme"]) {
            $overlayGuid = [string]$pwrOverlay.ActiveOverlayAcPowerScheme
            if ($overlayGuid -eq "961cc777-2547-4f9d-8174-7d86181b8a7a") {
                $result.Notes += "Windows 電源模式滑桿目前為「最佳電源效率 (Better Battery)」"
            } elseif ($overlayGuid -eq "ded574b5-45a0-4f42-8737-46345c09c238") {
                $result.Notes += "Windows 電源模式滑桿目前為「最佳效能 (Best Performance)」"
            }
        }
    } catch {}

    return [PSCustomObject]$result
}

function Get-NvidiaGpuSnapshot {
    $cmd = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    if ($null -eq $cmd) {
        return $null
    }

    $queryFields = "index,name,driver_version,temperature.gpu,utilization.gpu,utilization.memory,memory.used,memory.total,clocks.current.graphics,clocks.max.graphics,clocks.current.memory,clocks.max.memory,power.draw,power.limit,pstate,clocks_throttle_reasons.active"
    $gpus = @()

    try {
        $lines = @(& nvidia-smi --query-gpu=$queryFields --format=csv,noheader 2>$null)
        foreach ($line in $lines) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            $parts = $line -split ','
            if ($parts.Count -lt 16) { continue }

            $memUsed  = Parse-NumericValue $parts[6]
            $memTotal = Parse-NumericValue $parts[7]
            $memPct   = if ($null -ne $memUsed -and $null -ne $memTotal -and $memTotal -gt 0) {
                [math]::Round(($memUsed / $memTotal) * 100, 1)
            } else { $null }

            $curClk = Parse-NumericValue $parts[8]
            $maxClk = Parse-NumericValue $parts[9]
            $clkPct = if ($null -ne $curClk -and $null -ne $maxClk -and $maxClk -gt 0) {
                [math]::Round(($curClk / $maxClk) * 100, 1)
            } else { $null }

            $throttleMask = $parts[15].Trim()
            $throttleReasons = Convert-NvidiaThrottleMask -HexMask $throttleMask

            $gpus += [PSCustomObject]@{
                Index                = [int](Parse-NumericValue $parts[0])
                Name                 = $parts[1].Trim()
                DriverVersion        = $parts[2].Trim()
                TemperatureC         = Parse-NumericValue $parts[3]
                GpuUtilPercent       = Parse-NumericValue $parts[4]
                MemCtrlUtilPercent   = Parse-NumericValue $parts[5]
                VramUsedMB           = $memUsed
                VramTotalMB          = $memTotal
                VramUsedPercent      = $memPct
                GraphicsClockMHz     = $curClk
                MaxGraphicsClockMHz  = $maxClk
                ClockPercentOfMax    = $clkPct
                MemoryClockMHz       = Parse-NumericValue $parts[10]
                MaxMemoryClockMHz    = Parse-NumericValue $parts[11]
                PowerDrawW           = Parse-NumericValue $parts[12]
                PowerLimitW          = Parse-NumericValue $parts[13]
                PState               = $parts[14].Trim()
                ThrottleMaskHex      = $throttleMask
                ThrottleReasons      = $throttleReasons
            }
        }
    } catch {
        return $null
    }

    return @($gpus)
}

function Get-WindowsGamingSettings {
    $settings = [ordered]@{
        HagsEnabled             = $null
        HagsLabel               = "未知"
        GameModeEnabled         = $null
        GameDvrEnabled          = $null
        AppCaptureEnabled       = $null
        MpoDisabled             = $false
        PowerThrottlingDisabled = $null
    }

    try {
        $gd = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -ErrorAction SilentlyContinue
        if ($null -ne $gd -and $gd.PSObject.Properties["HwSchMode"]) {
            $settings.HagsEnabled = ([int]$gd.HwSchMode -eq 2)
            $settings.HagsLabel = if ([int]$gd.HwSchMode -eq 2) { "已開啟 (HwSchMode=2)" } else { "未開啟 (HwSchMode=$($gd.HwSchMode))" }
        }
    } catch {}

    try {
        $gb = Get-ItemProperty -Path "HKCU:\Software\Microsoft\GameBar" -ErrorAction SilentlyContinue
        if ($null -ne $gb -and $gb.PSObject.Properties["AutoGameModeEnabled"]) {
            $settings.GameModeEnabled = ([int]$gb.AutoGameModeEnabled -ne 0)
        }
    } catch {}

    try {
        $gcs = Get-ItemProperty -Path "HKCU:\System\GameConfigStore" -ErrorAction SilentlyContinue
        if ($null -ne $gcs -and $gcs.PSObject.Properties["GameDVR_Enabled"]) {
            $settings.GameDvrEnabled = ([int]$gcs.GameDVR_Enabled -ne 0)
        }
    } catch {}

    try {
        $dvr = Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" -ErrorAction SilentlyContinue
        if ($null -ne $dvr -and $dvr.PSObject.Properties["AppCaptureEnabled"]) {
            $settings.AppCaptureEnabled = ([int]$dvr.AppCaptureEnabled -ne 0)
        }
    } catch {}

    try {
        $dwm = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -ErrorAction SilentlyContinue
        if ($null -ne $dwm -and $dwm.PSObject.Properties["OverlayTestMode"] -and [int]$dwm.OverlayTestMode -eq 5) {
            $settings.MpoDisabled = $true
        }
    } catch {}

    return [PSCustomObject]$settings
}

function Get-RecentDiagnosticEvents {
    param([int]$LookbackMinutes = 60)

    $events = New-Object System.Collections.Generic.List[object]
    $startTime = (Get-Date).AddMinutes(-$LookbackMinutes)
    $accessDenied = $false

    # 1. System log: GPU TDR, CPU firmware throttling (ID 37), Disk/NVMe errors, WHEA, Power state changes
    try {
        $sysEvents = @(Get-WinEvent -FilterHashtable @{
            LogName   = 'System'
            StartTime = $startTime
        } -MaxEvents 400 -ErrorAction Stop)

        foreach ($ev in $sysEvents) {
            $prov = [string]$ev.ProviderName
            $id = [int]$ev.Id
            $category = $null
            $severity = "中"

            if ($prov -match '^(Display|nvlddmkm|amdkmdag|amdwddmg|igfx|dxgkrnl)' -or $id -eq 4101) {
                $category = "GPU 驅動異常 / TDR 重置"
                $severity = "高"
            } elseif ($prov -eq 'Microsoft-Windows-Kernel-Processor-Power' -and $id -in @(37, 34)) {
                $category = "CPU 韌體/溫控限頻"
                $severity = "高"
            } elseif ($prov -eq 'Microsoft-Windows-WHEA-Logger' -and $ev.Level -le 3) {
                $category = "硬體錯誤 (WHEA)"
                $severity = "高"
            } elseif ($prov -match '^(disk|stornvme|storahci|nvme|Ntfs)$' -and ($id -in @(7, 11, 50, 51, 55, 129, 140, 153) -or $ev.Level -le 2)) {
                $category = "磁碟 I/O 逾時或錯誤"
                $severity = "高"
            } elseif ($prov -eq 'Microsoft-Windows-Kernel-Power' -and $id -in @(41, 105, 506, 507)) {
                $category = "電源狀態變更 / 異常"
                $severity = if ($id -eq 41) { "高" } else { "中" }
            } elseif ($prov -match 'Thermal' -and $ev.Level -le 3) {
                $category = "系統過熱警示"
                $severity = "高"
            }

            if ($null -ne $category) {
                $msg = if ($ev.Message) { ($ev.Message -replace '\s+', ' ').Trim() } else { "" }
                if ($msg.Length -gt 240) { $msg = $msg.Substring(0, 240) + "..." }
                $events.Add([PSCustomObject]@{
                    TimeCreated = $ev.TimeCreated.ToString("yyyy-MM-dd HH:mm:ss")
                    LogName     = "System"
                    Provider    = $prov
                    EventId     = $id
                    Level       = [string]$ev.LevelDisplayName
                    Category    = $category
                    Severity    = $severity
                    Message     = $msg
                })
            }
        }
    } catch [System.UnauthorizedAccessException] {
        $accessDenied = $true
    } catch {
        if ($_.Exception.Message -match 'No events were found|找不到任何事件') {
            # Normal: no matching events
        } elseif ($_.Exception.Message -match 'unauthorized|存取被拒|access') {
            $accessDenied = $true
        }
    }

    # 2. Application log: LiveKernelEvent (141/117) or Application Hangs/Crashes
    if (-not $accessDenied) {
        try {
            $appEvents = @(Get-WinEvent -FilterHashtable @{
                LogName   = 'Application'
                StartTime = $startTime
                Id        = @(1000, 1001, 1002)
            } -MaxEvents 120 -ErrorAction Stop)

            foreach ($ev in $appEvents) {
                $prov = [string]$ev.ProviderName
                $id = [int]$ev.Id
                $msg = if ($ev.Message) { ($ev.Message -replace '\s+', ' ').Trim() } else { "" }

                $isRelevant = $false
                $category = "應用程式錯誤"
                $severity = "中"

                if ($id -eq 1001 -and $msg -match 'LiveKernelEvent|141|117|144|193|VIDEO_TDR') {
                    $isRelevant = $true
                    $category = "GPU 核心逾時 / LiveKernelEvent"
                    $severity = "高"
                } elseif ($id -in @(1000, 1002)) {
                    $isRelevant = $true
                    $category = if ($id -eq 1002) { "應用程式無回應 (Hang)" } else { "應用程式當機 (Crash)" }
                    $severity = "中"
                }

                if ($isRelevant) {
                    if ($msg.Length -gt 240) { $msg = $msg.Substring(0, 240) + "..." }
                    $events.Add([PSCustomObject]@{
                        TimeCreated = $ev.TimeCreated.ToString("yyyy-MM-dd HH:mm:ss")
                        LogName     = "Application"
                        Provider    = $prov
                        EventId     = $id
                        Level       = [string]$ev.LevelDisplayName
                        Category    = $category
                        Severity    = $severity
                        Message     = $msg
                    })
                }
            }
        } catch {}
    }

    $dedup = @($events | Sort-Object TimeCreated -Descending | Select-Object -First 30)
    return [PSCustomObject]@{
        AccessDenied = $accessDenied
        LookbackMins = $LookbackMinutes
        Count        = $dedup.Count
        Items        = $dedup
    }
}

function Invoke-GameFpsDropDiagnostics {
    param(
        [int]$SampleSeconds = 3,
        [int]$EventLookbackMinutes = 60,
        [string]$GameProcess = ""
    )

    if ($SampleSeconds -lt 1) { $SampleSeconds = 1 }
    if ($SampleSeconds -gt 15) { $SampleSeconds = 15 }

    $startedAt = Get-Date
    $isAdmin = Test-IsAdministrator
    $logicalProcessors = [Environment]::ProcessorCount
    if ($logicalProcessors -le 0) { $logicalProcessors = 1 }

    $warnings = New-Object System.Collections.Generic.List[string]
    $cimAvailable = $true

    # --- 1. OS & System Context ---
    $osInfo = [ordered]@{
        Caption          = [Environment]::OSVersion.VersionString
        BuildNumber      = [string][Environment]::OSVersion.Version.Build
        UptimeHours      = $null
        TotalRamMB       = $null
        FreeRamMB        = $null
        RamUsedPercent   = $null
        LastBootUpTime   = ""
    }

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $osInfo.Caption = $os.Caption
        $osInfo.BuildNumber = $os.BuildNumber
        $osInfo.TotalRamMB = [math]::Round(($os.TotalVisibleMemorySize / 1024.0), 0)
        $osInfo.FreeRamMB = [math]::Round(($os.FreePhysicalMemory / 1024.0), 0)
        if ($os.TotalVisibleMemorySize -gt 0) {
            $osInfo.RamUsedPercent = [math]::Round((($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize) * 100.0, 1)
        }
        if ($null -ne $os.LastBootUpTime) {
            $osInfo.LastBootUpTime = $os.LastBootUpTime.ToString("yyyy-MM-dd HH:mm:ss")
            $osInfo.UptimeHours = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1)
        }
    } catch {
        $cimAvailable = $false
        $warnings.Add("CIM/WMI 存取受限（可能處於沙盒環境）：部分系統、CPU、硬碟與 GPU 計數器資訊無法取得。")
    }

    # --- 2. Power & Battery ---
    $powerInfo = Get-PowerAndBatteryInfo

    # --- 3. Video Controllers (Display / Drivers / Refresh Rate) ---
    $videoControllers = @()
    if ($cimAvailable) {
        try {
            $vcs = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
            foreach ($vc in $vcs) {
                $videoControllers += [PSCustomObject]@{
                    Name               = [string]$vc.Name
                    DriverVersion      = [string]$vc.DriverVersion
                    Status             = [string]$vc.Status
                    CurrentRefreshRate = $vc.CurrentRefreshRate
                    Resolution         = if ($vc.CurrentHorizontalResolution -and $vc.CurrentVerticalResolution) {
                        "$($vc.CurrentHorizontalResolution)x$($vc.CurrentVerticalResolution)"
                    } else { "" }
                    AdapterRamMB       = if ($vc.AdapterRAM -gt 0) { [math]::Round($vc.AdapterRAM / 1MB, 0) } else { $null }
                }
            }
        } catch {}
    }

    # --- 4. Live Sampling Window (Start Snapshot -> Sleep -> End Snapshot) ---
    # 4a. Process CPU start snapshot
    $procStartMap = @{}
    $startProcs = @(Get-Process -ErrorAction SilentlyContinue)
    $visibleProcessCount = $startProcs.Count
    $isSandboxRestricted = (-not $cimAvailable) -or ($visibleProcessCount -le 5)

    foreach ($p in $startProcs) {
        try {
            $cpuSec = $p.TotalProcessorTime.TotalSeconds
            $procStartMap[$p.Id] = $cpuSec
        } catch {}
    }

    # 4b. NVIDIA GPU start sample
    $nvSample1 = Get-NvidiaGpuSnapshot

    # 4c. Live PerfFormattedData sample 1 (CPU / Memory / Disk / GPU)
    $perfCpuSamples = @()
    $perfMemSamples = @()
    $perfDiskSamples = @()
    $perfGpuEngineSamples = @()
    $perfGpuProcMemMap = @{}
    $perfGpuAdapterMem = @()
    $perfProcIoMap = @{}
    $perfNetBytesPerSec = 0

    $sampleIterations = [math]::Max(2, [math]::Min($SampleSeconds, 4))
    $sleepMs = [int][math]::Round(($SampleSeconds * 1000.0) / ($sampleIterations - 1))

    for ($iter = 0; $iter -lt $sampleIterations; $iter++) {
        if ($iter -gt 0) {
            Start-Sleep -Milliseconds $sleepMs
        }

        if ($cimAvailable) {
            try {
                $cpuInfo = Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" -ErrorAction Stop
                if ($null -ne $cpuInfo) {
                    $perfCpuSamples += [PSCustomObject]@{
                        PercentProcessorTime        = [double]$cpuInfo.PercentProcessorTime
                        PercentProcessorPerformance = [double]$cpuInfo.PercentProcessorPerformance
                        PercentProcessorUtility     = if ($cpuInfo.PSObject.Properties["PercentProcessorUtility"]) { [double]$cpuInfo.PercentProcessorUtility } else { $null }
                        ProcessorFrequencyMHz       = [double]$cpuInfo.ProcessorFrequency
                    }
                }
            } catch {
                try {
                    $cpuBasic = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop
                    if ($null -ne $cpuBasic) {
                        $perfCpuSamples += [PSCustomObject]@{
                            PercentProcessorTime        = [double]$cpuBasic.PercentProcessorTime
                            PercentProcessorPerformance = $null
                            PercentProcessorUtility     = $null
                            ProcessorFrequencyMHz       = $null
                        }
                    }
                } catch {}
            }

            try {
                $memPerf = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Memory -ErrorAction Stop
                if ($null -ne $memPerf) {
                    $perfMemSamples += [PSCustomObject]@{
                        AvailableMBytes           = [double]$memPerf.AvailableMBytes
                        PercentCommittedBytesInUse = [double]$memPerf.PercentCommittedBytesInUse
                        PagesPersec               = [double]$memPerf.PagesPersec
                        PageReadsPersec           = [double]$memPerf.PageReadsPersec
                        CommittedGB               = [math]::Round(($memPerf.CommittedBytes / 1GB), 2)
                        CommitLimitGB             = [math]::Round(($memPerf.CommitLimit / 1GB), 2)
                    }
                }
            } catch {}

            try {
                $disks = @(Get-CimInstance -ClassName Win32_PerfFormattedData_PerfDisk_PhysicalDisk -ErrorAction Stop)
                foreach ($d in $disks) {
                    $perfDiskSamples += [PSCustomObject]@{
                        Name                  = [string]$d.Name
                        PercentDiskTime       = [double]$d.PercentDiskTime
                        CurrentDiskQueueLength = [double]$d.CurrentDiskQueueLength
                        AvgReadMs             = [math]::Round(([double]$d.AvgDisksecPerRead * 1000.0), 2)
                        AvgWriteMs            = [math]::Round(([double]$d.AvgDisksecPerWrite * 1000.0), 2)
                        ReadMBps              = [math]::Round(([double]$d.DiskReadBytesPersec / 1MB), 2)
                        WriteMBps             = [math]::Round(([double]$d.DiskWriteBytesPersec / 1MB), 2)
                    }
                }
            } catch {}

            try {
                $gpuEngines = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop)
                foreach ($ge in $gpuEngines) {
                    $util = [double]$ge.UtilizationPercentage
                    if ($util -gt 0) {
                        $perfGpuEngineSamples += [PSCustomObject]@{
                            Name        = [string]$ge.Name
                            Utilization = $util
                        }
                    }
                }
            } catch {}

            # Last iteration: snapshot per-process IO, GPU memory, and Network
            if ($iter -eq ($sampleIterations - 1)) {
                try {
                    $gpuAdapters = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUAdapterMemory -ErrorAction Stop)
                    foreach ($ga in $gpuAdapters) {
                        $dedMB = [math]::Round(([double]$ga.DedicatedUsage / 1MB), 1)
                        $shrMB = [math]::Round(([double]$ga.SharedUsage / 1MB), 1)
                        $comMB = [math]::Round(([double]$ga.TotalCommitted / 1MB), 1)
                        if ($dedMB -gt 0 -or $shrMB -gt 0) {
                            $perfGpuAdapterMem += [PSCustomObject]@{
                                AdapterInstance   = [string]$ga.Name
                                DedicatedUsageMB  = $dedMB
                                SharedUsageMB     = $shrMB
                                TotalCommittedMB  = $comMB
                            }
                        }
                    }
                } catch {}

                try {
                    $gpuProcMems = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory -ErrorAction Stop)
                    foreach ($gpm in $gpuProcMems) {
                        if ($gpm.Name -match 'pid_(\d+)_') {
                            $gpid = [int]$Matches[1]
                            $dedMB = [math]::Round(([double]$gpm.DedicatedUsage / 1MB), 1)
                            $shrMB = [math]::Round(([double]$gpm.SharedUsage / 1MB), 1)
                            if (-not $perfGpuProcMemMap.ContainsKey($gpid)) {
                                $perfGpuProcMemMap[$gpid] = @{ DedicatedMB = 0.0; SharedMB = 0.0 }
                            }
                            $perfGpuProcMemMap[$gpid].DedicatedMB += $dedMB
                            $perfGpuProcMemMap[$gpid].SharedMB += $shrMB
                        }
                    }
                } catch {}

                try {
                    $procPerfs = @(Get-CimInstance -ClassName Win32_PerfFormattedData_PerfProc_Process -ErrorAction Stop)
                    foreach ($pp in $procPerfs) {
                        $ppid = [int]$pp.IDProcess
                        if ($ppid -le 0) { continue }
                        $ioMBps = [math]::Round(([double]$pp.IODataBytesPersec / 1MB), 2)
                        $perfProcIoMap[$ppid] = $ioMBps
                    }
                } catch {}

                try {
                    $nics = @(Get-CimInstance -ClassName Win32_PerfFormattedData_Tcpip_NetworkInterface -ErrorAction Stop)
                    foreach ($n in $nics) {
                        $perfNetBytesPerSec += [double]$n.BytesTotalPersec
                    }
                } catch {}
            }
        }
    }

    # 4d. NVIDIA GPU end sample (take peak/latest telemetry)
    $nvSample2 = Get-NvidiaGpuSnapshot
    $nvidiaGpus = @()
    if ($null -ne $nvSample2 -and $nvSample2.Count -gt 0) {
        for ($i = 0; $i -lt $nvSample2.Count; $i++) {
            $g2 = $nvSample2[$i]
            $g1 = if ($null -ne $nvSample1 -and $i -lt $nvSample1.Count) { $nvSample1[$i] } else { $null }
            if ($null -ne $g1) {
                # Merge throttle reasons seen in either sample and preserve peak temp / util / vram
                [string[]]$mergedReasons = @(@($g1.ThrottleReasons) + @($g2.ThrottleReasons) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
                $g2 | Add-Member -NotePropertyName "ThrottleReasons" -NotePropertyValue $mergedReasons -Force
                if ($null -ne $g1.TemperatureC -and ($null -eq $g2.TemperatureC -or $g1.TemperatureC -gt $g2.TemperatureC)) {
                    $g2.TemperatureC = $g1.TemperatureC
                }
                if ($null -ne $g1.GpuUtilPercent -and ($null -eq $g2.GpuUtilPercent -or $g1.GpuUtilPercent -gt $g2.GpuUtilPercent)) {
                    $g2.GpuUtilPercent = $g1.GpuUtilPercent
                }
                if ($null -ne $g1.VramUsedMB -and ($null -eq $g2.VramUsedMB -or $g1.VramUsedMB -gt $g2.VramUsedMB)) {
                    $g2.VramUsedMB = $g1.VramUsedMB
                    if ($g2.VramTotalMB -gt 0) {
                        $g2.VramUsedPercent = [math]::Round(($g2.VramUsedMB / $g2.VramTotalMB) * 100.0, 1)
                    }
                }
            }
            $nvidiaGpus += $g2
        }
    } elseif ($null -ne $nvSample1) {
        $nvidiaGpus = @($nvSample1)
    }

    # 4e. Process end snapshot -> compute true live CPU% + attach GPU & IO metrics
    $elapsedSec = [math]::Max(0.5, ((Get-Date) - $startedAt).TotalSeconds)
    $endProcs = @(Get-Process -ErrorAction SilentlyContinue)

    # Aggregate GPU engine utilization per PID & engine type (averaged across iterations)
    $gpuUtilByPid = @{}
    $gpuEnginesByPid = @{}
    $gpuAdaptersUsedByPid = @{}
    foreach ($ge in $perfGpuEngineSamples) {
        if ($ge.Name -match 'pid_(\d+)_luid_([^_]+_[^_]+)_.*engtype_(.+)$') {
            $gpid = [int]$Matches[1]
            $luid = $Matches[2]
            $engType = $Matches[3]
            $avgContrib = $ge.Utilization / [double]$sampleIterations

            if (-not $gpuUtilByPid.ContainsKey($gpid)) { $gpuUtilByPid[$gpid] = 0.0 }
            $gpuUtilByPid[$gpid] += $avgContrib

            if (-not $gpuEnginesByPid.ContainsKey($gpid)) { $gpuEnginesByPid[$gpid] = @{} }
            if (-not $gpuEnginesByPid[$gpid].ContainsKey($engType)) { $gpuEnginesByPid[$gpid][$engType] = 0.0 }
            $gpuEnginesByPid[$gpid][$engType] += $avgContrib

            if (-not $gpuAdaptersUsedByPid.ContainsKey($gpid)) { $gpuAdaptersUsedByPid[$gpid] = New-Object System.Collections.Generic.HashSet[string] }
            $null = $gpuAdaptersUsedByPid[$gpid].Add($luid)
        }
    }

    # Known background culprit categories
    $culpritRules = @(
        @{ Pattern = '^(TiWorker|TrustedInstaller|MoUsoCoreWorker|UsoClient|WaaSMedicAgent|wuauclt)$'; Role = "Windows Update 背景更新" },
        @{ Pattern = '^(MsMpEng|MpCmdRun|NisSrv|SecurityHealthService)$'; Role = "Windows Defender 即時掃描/背景掃描" },
        @{ Pattern = '^(SearchIndexer|SearchProtocolHost|SearchFilterHost)$'; Role = "Windows 搜尋索引建立" },
        @{ Pattern = '^(chrome|msedge|firefox|brave|opera|vivaldi)$'; Role = "瀏覽器 (硬體加速/分頁佔用記憶體與顯存)" },
        @{ Pattern = '^(obs64|obs32|NVIDIA Share|NVIDIA Overlay|nvcontainer|GameBar|GameBarFTServer|MedalEncoder|Overwolf|Outplayed)$'; Role = "錄影/即時重播/遊戲覆蓋層 (Overlay)" },
        @{ Pattern = '^(wallpaper64|wallpaper32|webwallpaper32)$'; Role = "動態桌布 (Wallpaper Engine 佔用 GPU/VRAM)" },
        @{ Pattern = '^(Discord|Teams|Slack|LINE)$'; Role = "通訊軟體 (硬體加速/語音覆蓋層)" },
        @{ Pattern = '^(steam|steamwebhelper|EpicGamesLauncher|Battle\.net|Agent|RiotClientServices|EADesktop|XboxPcApp|UbisoftConnect)$'; Role = "遊戲啟動器 (可能背景下載更新或編譯著色器)" },
        @{ Pattern = '^(OneDrive|GoogleDriveFS|Dropbox|iCloudDrive)$'; Role = "雲端同步程式 (背景磁碟與網路佔用)" },
        @{ Pattern = '^(ArmouryCrate|LightingService|iCUE|RazerSynapse|lghub|MSIAfterburner|RTSS)$'; Role = "硬體控制/燈效/監控輔助程式" }
    )

    $processMetrics = New-Object System.Collections.Generic.List[object]
    foreach ($p in $endProcs) {
        $procId = $p.Id
        if ($procId -eq 0) { continue }

        $liveCpuPct = 0.0
        try {
            $endCpu = $p.TotalProcessorTime.TotalSeconds
            if ($procStartMap.ContainsKey($procId)) {
                $deltaCpu = [math]::Max(0.0, ($endCpu - $procStartMap[$procId]))
                $liveCpuPct = [math]::Round(($deltaCpu / ($elapsedSec * $logicalProcessors)) * 100.0, 1)
                if ($liveCpuPct -gt 100.0) { $liveCpuPct = 100.0 }
            }
        } catch {}

        $wsMB = [math]::Round(($p.WorkingSet64 / 1MB), 1)
        $privMB = [math]::Round(($p.PrivateMemorySize64 / 1MB), 1)
        $ioMBps = if ($perfProcIoMap.ContainsKey($procId)) { $perfProcIoMap[$procId] } else { 0.0 }
        $gpuPct = if ($gpuUtilByPid.ContainsKey($procId)) { [math]::Round($gpuUtilByPid[$procId], 1) } else { 0.0 }
        $vramDedMB = if ($perfGpuProcMemMap.ContainsKey($procId)) { [math]::Round($perfGpuProcMemMap[$procId].DedicatedMB, 1) } else { 0.0 }
        $vramShrMB = if ($perfGpuProcMemMap.ContainsKey($procId)) { [math]::Round($perfGpuProcMemMap[$procId].SharedMB, 1) } else { 0.0 }

        $engSummary = ""
        if ($gpuEnginesByPid.ContainsKey($procId)) {
            $parts = @()
            foreach ($k in ($gpuEnginesByPid[$procId].Keys | Sort-Object { $gpuEnginesByPid[$procId][$_] } -Descending)) {
                $v = [math]::Round($gpuEnginesByPid[$procId][$k], 1)
                if ($v -ge 0.5) { $parts += "${k}:${v}%" }
            }
            $engSummary = $parts -join ", "
        }

        $priority = ""
        try { $priority = [string]$p.PriorityClass } catch {}

        $exePath = ""
        try { $exePath = [string]$p.Path } catch {}

        $culpritRole = ""
        foreach ($r in $culpritRules) {
            if ($p.ProcessName -match $r.Pattern) {
                $culpritRole = $r.Role
                break
            }
        }

        $isTargetGame = $false
        if (-not [string]::IsNullOrWhiteSpace($GameProcess)) {
            $cleanTarget = ($GameProcess -replace '\.exe$', '').Trim()
            if ($p.ProcessName -like "*$cleanTarget*") {
                $isTargetGame = $true
            }
        }

        $processMetrics.Add([PSCustomObject]@{
            ProcessId      = $procId
            Name           = $p.ProcessName
            CpuPercent     = $liveCpuPct
            MemoryMB       = $wsMB
            PrivateMemMB   = $privMB
            DiskIoMBps     = $ioMBps
            GpuPercent     = $gpuPct
            GpuEngines     = $engSummary
            VramDedicatedMB = $vramDedMB
            VramSharedMB   = $vramShrMB
            PriorityClass  = $priority
            ExecutablePath = $exePath
            CulpritRole    = $culpritRole
            IsTargetGame   = $isTargetGame
        })
    }

    # --- 5. Hardware CPU Info & ACPI Thermal ---
    $cpuSummary = [ordered]@{
        Name                 = "無法取得"
        Cores                = $null
        LogicalProcessors    = $logicalProcessors
        MaxClockMHz          = $null
        CurrentClockMHz      = $null
        LiveFrequencyMHz     = $null
        CpuLoadPercent       = $null
        ProcessorPerfPercent = $null
        AcpiThermalZonesC    = @()
    }

    if ($cimAvailable) {
        try {
            $procs = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)
            if ($procs.Count -gt 0) {
                $c = $procs[0]
                $cpuSummary.Name = ([string]$c.Name).Trim()
                $cpuSummary.Cores = $c.NumberOfCores
                $cpuSummary.MaxClockMHz = $c.MaxClockSpeed
                $cpuSummary.CurrentClockMHz = $c.CurrentClockSpeed
                $cpuSummary.CpuLoadPercent = $c.LoadPercentage
            }
        } catch {}

        try {
            $tzs = @(Get-CimInstance -Namespace "root\wmi" -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop)
            foreach ($tz in $tzs) {
                if ($tz.CurrentTemperature -gt 0) {
                    $tempC = [math]::Round((($tz.CurrentTemperature / 10.0) - 273.15), 1)
                    if ($tempC -gt 0 -and $tempC -lt 130) {
                        $cpuSummary.AcpiThermalZonesC += [PSCustomObject]@{
                            InstanceName = [string]$tz.InstanceName
                            TempC        = $tempC
                        }
                    }
                }
            }
        } catch {}
    }

    if ($perfCpuSamples.Count -gt 0) {
        $cpuSummary.CpuLoadPercent = [math]::Round((($perfCpuSamples | Measure-Object -Property PercentProcessorTime -Average).Average), 1)
        $perfVals = @($perfCpuSamples | Where-Object { $null -ne $_.PercentProcessorPerformance })
        if ($perfVals.Count -gt 0) {
            $cpuSummary.ProcessorPerfPercent = [math]::Round((($perfVals | Measure-Object -Property PercentProcessorPerformance -Average).Average), 1)
        }
        $freqVals = @($perfCpuSamples | Where-Object { $null -ne $_.ProcessorFrequencyMHz -and $_.ProcessorFrequencyMHz -gt 0 })
        if ($freqVals.Count -gt 0) {
            $cpuSummary.LiveFrequencyMHz = [math]::Round((($freqVals | Measure-Object -Property ProcessorFrequencyMHz -Average).Average), 0)
        }
    }

    # --- 6. Memory & Pagefile Summary ---
    $memSummary = [ordered]@{
        TotalRamMB                = $osInfo.TotalRamMB
        AvailableRamMB            = $osInfo.FreeRamMB
        RamUsedPercent            = $osInfo.RamUsedPercent
        PercentCommittedBytesInUse = $null
        CommittedGB               = $null
        CommitLimitGB             = $null
        AvgPagesPerSec            = $null
        AvgPageReadsPerSec        = $null
        Pagefiles                 = @()
    }

    if ($perfMemSamples.Count -gt 0) {
        $memSummary.AvailableRamMB = [math]::Round((($perfMemSamples | Measure-Object -Property AvailableMBytes -Average).Average), 0)
        $memSummary.PercentCommittedBytesInUse = [math]::Round((($perfMemSamples | Measure-Object -Property PercentCommittedBytesInUse -Average).Average), 1)
        $memSummary.CommittedGB = $perfMemSamples[-1].CommittedGB
        $memSummary.CommitLimitGB = $perfMemSamples[-1].CommitLimitGB
        $memSummary.AvgPagesPerSec = [math]::Round((($perfMemSamples | Measure-Object -Property PagesPersec -Average).Average), 1)
        $memSummary.AvgPageReadsPerSec = [math]::Round((($perfMemSamples | Measure-Object -Property PageReadsPersec -Average).Average), 1)
        if ($null -ne $memSummary.TotalRamMB -and $memSummary.TotalRamMB -gt 0) {
            $memSummary.RamUsedPercent = [math]::Round((($memSummary.TotalRamMB - $memSummary.AvailableRamMB) / $memSummary.TotalRamMB) * 100.0, 1)
        }
    }

    if ($cimAvailable) {
        try {
            $pfs = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction Stop)
            foreach ($pf in $pfs) {
                $memSummary.Pagefiles += [PSCustomObject]@{
                    Name            = [string]$pf.Name
                    AllocatedBaseMB = [int]$pf.AllocatedBaseSize
                    CurrentUsageMB  = [int]$pf.CurrentUsage
                    PeakUsageMB     = [int]$pf.PeakUsage
                }
            }
        } catch {}
    }

    # --- 7. Disk I/O & Free Space Summary ---
    $diskPerfSummary = @()
    if ($perfDiskSamples.Count -gt 0) {
        $groupedDisks = $perfDiskSamples | Group-Object -Property Name
        foreach ($g in $groupedDisks) {
            $diskPerfSummary += [PSCustomObject]@{
                Name                  = $g.Name
                AvgPercentDiskTime    = [math]::Round((($g.Group | Measure-Object -Property PercentDiskTime -Average).Average), 1)
                MaxPercentDiskTime    = [math]::Round((($g.Group | Measure-Object -Property PercentDiskTime -Maximum).Maximum), 1)
                AvgQueueLength        = [math]::Round((($g.Group | Measure-Object -Property CurrentDiskQueueLength -Average).Average), 2)
                MaxAvgReadMs          = [math]::Round((($g.Group | Measure-Object -Property AvgReadMs -Maximum).Maximum), 2)
                MaxAvgWriteMs         = [math]::Round((($g.Group | Measure-Object -Property AvgWriteMs -Maximum).Maximum), 2)
                AvgReadMBps           = [math]::Round((($g.Group | Measure-Object -Property ReadMBps -Average).Average), 2)
                AvgWriteMBps          = [math]::Round((($g.Group | Measure-Object -Property WriteMBps -Average).Average), 2)
            }
        }
    }

    $logicalDisks = @()
    if ($cimAvailable) {
        try {
            $lds = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction Stop)
            foreach ($ld in $lds) {
                $sizeGB = if ($ld.Size -gt 0) { [math]::Round(($ld.Size / 1GB), 1) } else { 0 }
                $freeGB = if ($ld.FreeSpace -ge 0) { [math]::Round(($ld.FreeSpace / 1GB), 1) } else { 0 }
                $freePct = if ($ld.Size -gt 0) { [math]::Round(($ld.FreeSpace / $ld.Size) * 100.0, 1) } else { 0 }
                $logicalDisks += [PSCustomObject]@{
                    Drive   = [string]$ld.DeviceID
                    Label   = [string]$ld.VolumeName
                    SizeGB  = $sizeGB
                    FreeGB  = $freeGB
                    FreePct = $freePct
                }
            }
        } catch {}
    }

    # --- 8. Windows Gaming Settings & Recent Events ---
    $gamingSettings = Get-WindowsGamingSettings
    $recentEvents = Get-RecentDiagnosticEvents -LookbackMinutes $EventLookbackMinutes
    if ($recentEvents.AccessDenied) {
        $warnings.Add("Windows 事件檢視器 (System/Application) 存取被拒，無法讀取近期的顯卡驅動重置 (TDR) 或 CPU 降頻事件。")
    }

    # --- 9. Top Consumer Rankings ---
    $topCpu  = @($processMetrics | Sort-Object CpuPercent -Descending | Select-Object -First 12)
    $topMem  = @($processMetrics | Sort-Object MemoryMB -Descending | Select-Object -First 12)
    $topDisk = @($processMetrics | Where-Object { $_.DiskIoMBps -gt 0 } | Sort-Object DiskIoMBps -Descending | Select-Object -First 10)
    $topGpu  = @($processMetrics | Where-Object { $_.GpuPercent -gt 0 -or $_.VramDedicatedMB -gt 0 -or $_.VramSharedMB -gt 0 } | Sort-Object @{ Expression = { $_.GpuPercent }; Descending = $true }, @{ Expression = { $_.VramDedicatedMB }; Descending = $true } | Select-Object -First 12)
    $activeCulprits = @($processMetrics | Where-Object {
        -not [string]::IsNullOrWhiteSpace($_.CulpritRole) -and
        ($_.CpuPercent -ge 5.0 -or $_.GpuPercent -ge 5.0 -or $_.VramDedicatedMB -ge 200.0 -or $_.DiskIoMBps -ge 5.0 -or $_.MemoryMB -ge 1024.0)
    } | Sort-Object @{ Expression = { $_.CpuPercent + $_.GpuPercent }; Descending = $true })

    $targetGameMatches = if (-not [string]::IsNullOrWhiteSpace($GameProcess)) {
        @($processMetrics | Where-Object { $_.IsTargetGame })
    } else { @() }

    # --- 10. Automated Rule-Based Anomaly Detection (Findings) ---
    $findings = New-Object System.Collections.Generic.List[object]

    $addFinding = {
        param([string]$Severity, [string]$Category, [string]$Title, [string]$Evidence, [string]$Suggestion)
        $order = switch ($Severity) { "高" { 1 } "中" { 2 } default { 3 } }
        $findings.Add([PSCustomObject]@{
            Severity   = $Severity
            SortOrder  = $order
            Category   = $Category
            Title      = $Title
            Evidence   = $Evidence
            Suggestion = $Suggestion
        })
    }

    if ($isSandboxRestricted) {
        & $addFinding "高" "診斷環境限制" "收集腳本執行於受限沙盒環境，僅取得部分系統資料" `
            "可見程序數: $visibleProcessCount | CIM 可用: $cimAvailable | 事件日誌受限: $($recentEvents.AccessDenied)" `
            "請在非沙盒環境（本機 PowerShell 或授權直接於主機執行）重新執行收集腳本，才能完整取得所有背景程式、CPU/GPU/VRAM 計數器與系統事件。"
    }

    # 10a. Power & Battery Checks
    if ($powerInfo.IsLaptopOrBattery -and $powerInfo.PowerLineStatus -eq "Offline") {
        & $addFinding "高" "供電與電源模式" "筆電目前使用電池供電（未接通外接電源）" `
            "PowerLineStatus=Offline, 電量=$($powerInfo.BatteryPercent)%, 電源計畫=$($powerInfo.ActiveSchemeName)" `
            "筆電拔電或變壓器接觸不良會立即觸發 CPU/GPU 功耗上限與 FPS 鎖定（常掉至 30 FPS 以下）。請確認原廠變壓器已插緊且供電燈號亮起。"
    }

    if ($powerInfo.SchemeType -eq "PowerSaver") {
        & $addFinding "高" "供電與電源模式" "Windows 電源計畫處於「省電模式 (Power Saver)」" `
            "ActiveScheme=$($powerInfo.ActiveSchemeName) ($($powerInfo.ActiveSchemeGuid))" `
            "省電模式會大幅壓低處理器最大時脈與加速反應。建議切換至「平衡」或「高效能」，並於筆電控制中心切至效能/遊戲模式。"
    } elseif ($powerInfo.SchemeType -eq "Balanced" -and $powerInfo.IsLaptopOrBattery) {
        & $addFinding "正常" "供電與電源模式" "電源計畫為平衡模式（筆電常見預設）" `
            "ActiveScheme=$($powerInfo.ActiveSchemeName), 供電狀態=$($powerInfo.PowerLineStatus)" `
            "現代 Windows 11 筆電預設使用平衡計畫搭配廠商控制中心（如 Armoury Crate / Legion Vantage / PredatorSense），建議確認廠商模式非「安靜/省電」模式。"
    }

    # 10b. NVIDIA GPU Thermal, Throttle, Clock & VRAM Checks
    foreach ($gpu in $nvidiaGpus) {
        $activeCriticalThrottles = @($gpu.ThrottleReasons | Where-Object { $_ -match 'HwThermalSlowdown|SwThermalSlowdown|HwPowerBrakeSlowdown|HwSlowdown' })
        $activePowerCap = @($gpu.ThrottleReasons | Where-Object { $_ -match 'SwPowerCap' })

        if ($activeCriticalThrottles.Count -gt 0) {
            & $addFinding "高" "GPU 溫度與降頻" "偵測到顯卡觸發硬體／溫控降頻 ($($gpu.Name))" `
                "降頻原因: $($activeCriticalThrottles -join ' / ') | 溫度: $($gpu.TemperatureC)°C | 時脈: $($gpu.GraphicsClockMHz)/$($gpu.MaxGraphicsClockMHz) MHz | 功耗: $($gpu.PowerDrawW) W | PState: $($gpu.PState)" `
                "這是從 60 FPS 驟降至 <30 FPS 最常見的直接元凶！請檢查筆電散熱風口是否積灰/被遮擋、風扇是否正常轉動、變壓器瓦數是否足夠，或使用散熱墊／清潔風扇與重塗散熱膏。"
        } elseif ($null -ne $gpu.TemperatureC -and $gpu.TemperatureC -ge 85) {
            & $addFinding "高" "GPU 溫度與降頻" "GPU 溫度過高，已接近或進入溫控降頻門檻 ($($gpu.TemperatureC)°C)" `
                "$($gpu.Name) 溫度=$($gpu.TemperatureC)°C, 使用率=$($gpu.GpuUtilPercent)%, 時脈=$($gpu.GraphicsClockMHz) MHz" `
                "筆電 GPU 超過 85–87°C 通常會開始降頻掉幀。建議清理散熱出風口、墊高機身加強進風，並開啟風扇加速/遊戲散熱檔位。"
        } elseif ($null -ne $gpu.TemperatureC -and $gpu.TemperatureC -ge 78) {
            & $addFinding "中" "GPU 溫度與降頻" "GPU 溫度偏高 ($($gpu.TemperatureC)°C)" `
                "$($gpu.Name) 溫度=$($gpu.TemperatureC)°C, 時脈=$($gpu.GraphicsClockMHz)/$($gpu.MaxGraphicsClockMHz) MHz" `
                "目前溫度已偏高，長時間打副本或室溫較高時容易進一步觸發溫控降頻，建議留意散熱狀況。"
        } else {
            & $addFinding "正常" "GPU 溫度與降頻" "GPU 溫度與降頻狀態目前正常 ($($gpu.Name))" `
                "溫度=$($gpu.TemperatureC)°C, 使用率=$($gpu.GpuUtilPercent)%, 時脈=$($gpu.GraphicsClockMHz) MHz, PState=$($gpu.PState), 功耗=$($gpu.PowerDrawW) W" `
                "若僅在遊戲卡頓當下過熱，請於發生掉幀的當下立即再次執行本診斷以捕捉峰值狀態。"
        }

        if ($activePowerCap.Count -gt 0 -and $null -ne $gpu.GpuUtilPercent -and $gpu.GpuUtilPercent -ge 70) {
            & $addFinding "中" "GPU 溫度與降頻" "GPU 處於軟體功耗牆上限 (SwPowerCap)" `
                "$($gpu.Name) 功耗=$($gpu.PowerDrawW) W (上限: $($gpu.PowerLimitW) W), 使用率=$($gpu.GpuUtilPercent)%" `
                "若為筆電，請確認控制中心未切至安靜/省電檔位，且未啟用 NVIDIA GeForce Experience 的 Battery Boost / WhisperMode 鎖幀。"
        }

        # VRAM exhaustion check (critical for 4GB/6GB GPUs!)
        if ($null -ne $gpu.VramUsedPercent -and $gpu.VramUsedPercent -ge 90) {
            & $addFinding "高" "VRAM 顯存壓力" "GPU 專用顯存 (VRAM) 已幾乎耗盡 ($($gpu.VramUsedPercent)%)" `
                "$($gpu.Name) VRAM 已用 $($gpu.VramUsedMB) / $($gpu.VramTotalMB) MiB ($($gpu.VramUsedPercent)%)" `
                "當 VRAM 滿載並溢出至系統共用記憶體 (Shared GPU Memory) 時，經由 PCIe 搬運貼圖會導致幀數瞬間從 60 FPS 暴跌至 15–25 FPS！建議關閉背景瀏覽器/動態桌布/錄影軟體，並調降遊戲材質品質 (Texture Quality) 或解析度縮放。"
        } elseif ($null -ne $gpu.VramUsedPercent -and $gpu.VramUsedPercent -ge 80) {
            & $addFinding "中" "VRAM 顯存壓力" "GPU 專用顯存使用率偏高 ($($gpu.VramUsedPercent)%)" `
                "$($gpu.Name) VRAM 已用 $($gpu.VramUsedMB) / $($gpu.VramTotalMB) MiB" `
                "顯存餘量不多（尤其 4GB/6GB 顯卡），副本特效較多或背景程式佔用顯存時極易爆顯存掉幀。"
        } elseif ($null -ne $gpu.VramTotalMB -and $gpu.VramTotalMB -le 4096) {
            & $addFinding "正常" "VRAM 顯存壓力" "目前 VRAM 使用率正常，但顯卡為 4GB 顯存機型需留意背景佔用" `
                "$($gpu.Name) VRAM 已用 $($gpu.VramUsedMB) / $($gpu.VramTotalMB) MiB ($($gpu.VramUsedPercent)%)" `
                "4GB VRAM 在現代遊戲與背景硬體加速軟體同時開啟時較容易滿載，若卡頓發生時請觀察 VRAM 是否逼近 3800+ MiB。"
        }

        # Stuck in low P-State under load or low clock under load
        if ($null -ne $gpu.GpuUtilPercent -and $gpu.GpuUtilPercent -ge 50 -and $null -ne $gpu.ClockPercentOfMax -and $gpu.ClockPercentOfMax -le 45) {
            & $addFinding "高" "GPU 溫度與降頻" "GPU 在高負載下時脈異常偏低（疑似卡在低功耗狀態）" `
                "GPU 使用率=$($gpu.GpuUtilPercent)%, 目前時脈=$($gpu.GraphicsClockMHz) MHz / 最大 $($gpu.MaxGraphicsClockMHz) MHz ($($gpu.ClockPercentOfMax)%), PState=$($gpu.PState)" `
                "常見原因：剛發生驅動程式重置 (TDR)、拔電切換、或溫控鎖頻。可嘗試按 Win+Ctrl+Shift+B 重置顯示驅動，或重新插拔電源與重啟遊戲。"
        }
    }

    # Check Windows GPU Adapter Shared Memory spillover
    $maxSharedMB = 0.0
    foreach ($ga in $perfGpuAdapterMem) {
        if ($ga.SharedUsageMB -gt $maxSharedMB) { $maxSharedMB = $ga.SharedUsageMB }
    }
    if ($maxSharedMB -ge 1024) {
        & $addFinding "中" "VRAM 顯存壓力" "偵測到較高的共用 GPU 記憶體 (Shared GPU Memory) 使用量" `
            "最高單卡 Shared GPU Memory = $maxSharedMB MB" `
            "若此數值伴隨專用 VRAM 接近滿載，代表顯存已溢出到主記憶體造成嚴重掉幀；若為內顯佔用，請確認遊戲是否誤用到內顯 (iGPU) 而非獨立顯卡。"
    }

    # 10c. CPU Throttling & Saturation
    if ($null -ne $cpuSummary.ProcessorPerfPercent -and $cpuSummary.ProcessorPerfPercent -lt 65 -and $null -ne $cpuSummary.CpuLoadPercent -and $cpuSummary.CpuLoadPercent -ge 25) {
        & $addFinding "高" "CPU 降頻與效能" "偵測到 CPU 嚴重降頻（處理器效能百分比過低）" `
            "CPU 使用率=$($cpuSummary.CpuLoadPercent)%, % Processor Performance=$($cpuSummary.ProcessorPerfPercent)%, 目前頻率=$($cpuSummary.LiveFrequencyMHz) MHz (標稱上限 $($cpuSummary.MaxClockMHz) MHz)" `
            "CPU 在負載下被壓在 $($cpuSummary.ProcessorPerfPercent)% 效能（常見於過熱降頻、BD PROCHOT 鎖頻或電源上限）。請檢查散熱、電源計畫（最大處理器狀態是否非 100%）與變壓器供電。"
    } elseif ($null -ne $cpuSummary.CpuLoadPercent -and $cpuSummary.CpuLoadPercent -ge 85) {
        & $addFinding "高" "CPU 降頻與效能" "CPU 總體使用率過高 ($($cpuSummary.CpuLoadPercent)%)" `
            "CPU 平均使用率=$($cpuSummary.CpuLoadPercent)%, 最高耗用程序: $(($topCpu | Select-Object -First 3 | ForEach-Object { "$($_.Name) ($($_.CpuPercent)%)" }) -join ', ')" `
            "CPU 滿載會導致主執行緒無法及時送出畫面給 GPU（CPU 瓶頸），造成劇烈卡頓與幀數暴跌。請檢查下方高耗用背景程序。"
    } elseif ($null -ne $cpuSummary.CpuLoadPercent) {
        & $addFinding "正常" "CPU 降頻與效能" "CPU 整體負載與頻率狀態正常" `
            "CPU 使用率=$($cpuSummary.CpuLoadPercent)%, % Processor Performance=$($cpuSummary.ProcessorPerfPercent)%, 頻率=$($cpuSummary.LiveFrequencyMHz) MHz" `
            "無明顯即時 CPU 瓶頸或鎖頻現象。"
    }

    # ACPI thermal warning
    $hotTz = @($cpuSummary.AcpiThermalZonesC | Where-Object { $_.TempC -ge 88 })
    if ($hotTz.Count -gt 0) {
        $maxTemp = ($hotTz | Measure-Object -Property TempC -Maximum).Maximum
        & $addFinding "高" "CPU 降頻與效能" "主機板/ACPI 感測器溫度過高 ($maxTemp°C)" `
            "高溫感測器: $(($hotTz | ForEach-Object { "$($_.InstanceName)=$($_.TempC)°C" }) -join '; ')" `
            "高溫極易觸發 CPU/GPU 同步降頻，請立即改善散熱環境。"
    }

    # 10d. Memory & Paging Pressure
    if ($null -ne $memSummary.RamUsedPercent -and ($memSummary.RamUsedPercent -ge 90 -or ($null -ne $memSummary.AvailableRamMB -and $memSummary.AvailableRamMB -lt 1536))) {
        & $addFinding "高" "記憶體與分頁檔" "系統可用實體記憶體嚴重不足 ($($memSummary.RamUsedPercent)%)" `
            "總記憶體=$($memSummary.TotalRamMB) MB, 可用=$($memSummary.AvailableRamMB) MB, Commit=$($memSummary.CommittedGB)/$($memSummary.CommitLimitGB) GB ($($memSummary.PercentCommittedBytesInUse)%)" `
            "記憶體爆滿會迫使 Windows 頻繁將資料搬移至硬碟分頁檔，造成嚴重掉幀與瞬間凍結。請關閉吃記憶體的瀏覽器分頁或背景 Electron 應用程式。"
    } elseif ($null -ne $memSummary.RamUsedPercent -and $memSummary.RamUsedPercent -ge 82) {
        & $addFinding "中" "記憶體與分頁檔" "系統記憶體使用率偏高 ($($memSummary.RamUsedPercent)%)" `
            "總記憶體=$($memSummary.TotalRamMB) MB, 可用=$($memSummary.AvailableRamMB) MB, Commit=$($memSummary.PercentCommittedBytesInUse)%" `
            "剩餘記憶體較緊繃，進入大型副本或長時間遊玩後可能引發分頁置換卡頓。"
    } elseif ($null -ne $memSummary.RamUsedPercent) {
        & $addFinding "正常" "記憶體與分頁檔" "實體記憶體空間充足" `
            "已用=$($memSummary.RamUsedPercent)%, 可用=$($memSummary.AvailableRamMB) / $($memSummary.TotalRamMB) MB" `
            "目前無明顯記憶體耗盡風險。"
    }

    if ($null -ne $memSummary.AvgPageReadsPerSec -and $memSummary.AvgPageReadsPerSec -ge 200) {
        & $addFinding "高" "記憶體與分頁檔" "硬體分頁錯誤 (Hard Page Faults) 飆高" `
            "Page Reads/sec=$($memSummary.AvgPageReadsPerSec), Pages/sec=$($memSummary.AvgPagesPerSec)" `
            "系統正頻繁從磁碟讀回分頁資料，這會直接引發遊戲卡頓與掉幀，建議釋放實體記憶體。"
    }

    # 10e. Disk I/O Bottleneck & Low Free Space
    $busyDisks = @($diskPerfSummary | Where-Object { $_.Name -ne "_Total" -and ($_.AvgPercentDiskTime -ge 80 -or $_.MaxAvgReadMs -ge 30 -or $_.MaxAvgWriteMs -ge 30) })
    if ($busyDisks.Count -gt 0) {
        $evText = ($busyDisks | ForEach-Object { "$($_.Name): 忙碌 $($_.AvgPercentDiskTime)%, 讀取延遲 $($_.MaxAvgReadMs)ms, 寫入延遲 $($_.MaxAvgWriteMs)ms" }) -join " | "
        & $addFinding "高" "硬碟 I/O 瓶頸" "偵測到磁碟滿載或讀寫延遲過高" `
            $evText `
            "硬碟讀寫塞車會導致遊戲動態載入貼圖/著色器時嚴重掉幀。請查看 Top 磁碟 I/O 程序是否正進行 Windows Update、防毒掃描或遊戲背景更新。"
    }

    $lowSpaceDrives = @($logicalDisks | Where-Object { $_.FreePct -lt 10 -or $_.FreeGB -lt 15 })
    if ($lowSpaceDrives.Count -gt 0) {
        $evText = ($lowSpaceDrives | ForEach-Object { "$($_.Drive) 剩餘 $($_.FreeGB) GB ($($_.FreePct)%)" }) -join ", "
        & $addFinding "中" "硬碟 I/O 瓶頸" "磁碟可用空間偏低（可能影響 SSD 寫入效能與著色器快取）" `
            $evText `
            "SSD 剩餘空間低於 10% 時 SLC Cache 空間不足，容易在寫入分頁檔或著色器快取時產生明顯卡頓。建議清理磁碟保留至少 15% 可用空間。"
    }

    # 10f. Background Resource Culprits
    if ($activeCulprits.Count -gt 0) {
        $highCulprits = @($activeCulprits | Where-Object { $_.CpuPercent -ge 15 -or $_.GpuPercent -ge 15 -or $_.DiskIoMBps -ge 20 -or $_.VramDedicatedMB -ge 600 })
        $sev = if ($highCulprits.Count -gt 0) { "高" } else { "中" }
        $listText = ($activeCulprits | Select-Object -First 6 | ForEach-Object {
            "$($_.Name) [CPU:$($_.CpuPercent)% GPU:$($_.GpuPercent)% VRAM:$($_.VramDedicatedMB)MB RAM:$($_.MemoryMB)MB IO:$($_.DiskIoMBps)MB/s] ($($_.CulpritRole))"
        }) -join "; "
        & $addFinding $sev "背景資源搶佔" "偵測到常見背景程式正在消耗明顯資源 ($($activeCulprits.Count) 項)" `
            $listText `
            "建議在遊玩時暫停下載/掃描、關閉高顯存佔用的瀏覽器分頁或動態桌布，並於 Discord/瀏覽器測試關閉硬體加速。"
    }

    # 10g. Recent Critical Windows Events (TDR / Kernel-Processor-Power 37 / Disk / WHEA)
    if ($recentEvents.Count -gt 0) {
        $highEvents = @($recentEvents.Items | Where-Object { $_.Severity -eq "高" })
        if ($highEvents.Count -gt 0) {
            $cats = ($highEvents | Group-Object Category | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join ", "
            & $addFinding "高" "系統事件與驅動異常" "過去 $EventLookbackMinutes 分鐘內記錄到關鍵系統異常事件 ($($highEvents.Count) 筆)" `
                "分類統計: $cats | 最新一筆: [$($highEvents[0].TimeCreated)] $($highEvents[0].Provider) (ID $($highEvents[0].EventId))" `
                "若為 GPU TDR (4101 / LiveKernelEvent 141) 代表顯卡驅動曾當機重置；若為 Event ID 37 代表韌體強制限制 CPU 頻率；若為磁碟逾時代表 SSD/HDD 異常。請檢視下方事件明細。"
        } else {
            & $addFinding "中" "系統事件與驅動異常" "過去 $EventLookbackMinutes 分鐘內有 $($recentEvents.Count) 筆電源或應用程式事件" `
                "最新一筆: [$($recentEvents.Items[0].TimeCreated)] $($recentEvents.Items[0].Provider) (ID $($recentEvents.Items[0].EventId)) - $($recentEvents.Items[0].Category)" `
                "請檢查事件時間點是否剛好與遊戲掉幀發生的時間吻合。"
        }
    } elseif (-not $recentEvents.AccessDenied) {
        & $addFinding "正常" "系統事件與驅動異常" "過去 $EventLookbackMinutes 分鐘內無顯卡驅動重置 (TDR) 或 CPU 降頻事件" `
            "System / Application 日誌檢查通過" `
            "近期系統底層無紀錄到顯卡重置、WHEA 硬體錯誤或磁碟逾時。"
    }

    # 10h. Display Refresh Rate & Gaming Settings Checks
    $lowRefreshDisplays = @($videoControllers | Where-Object { $null -ne $_.CurrentRefreshRate -and $_.CurrentRefreshRate -gt 0 -and $_.CurrentRefreshRate -lt 55 })
    if ($lowRefreshDisplays.Count -gt 0) {
        $evText = ($lowRefreshDisplays | ForEach-Object { "$($_.Name): $($_.CurrentRefreshRate)Hz ($($_.Resolution))" }) -join ", "
        & $addFinding "高" "顯示與遊戲設定" "偵測到螢幕更新率低於 60Hz" `
            $evText `
            "螢幕更新率若被重設為 30Hz/48Hz（常見於外接螢幕、筆電省電切換或開啟 V-Sync），會直接導致遊戲鎖在 30 FPS。請至 Windows 顯示設定調回最高更新率。"
    }

    if ($gamingSettings.GameDvrEnabled -eq $true -or $gamingSettings.AppCaptureEnabled -eq $true) {
        & $addFinding "中" "顯示與遊戲設定" "Windows 遊戲列背景錄影 (Game DVR / AppCapture) 為開啟狀態" `
            "GameDVR_Enabled=$($gamingSettings.GameDvrEnabled), AppCaptureEnabled=$($gamingSettings.AppCaptureEnabled)" `
            "背景錄影會持續佔用 GPU 編碼器與 VRAM（在 4GB VRAM 顯卡上影響特別顯著），若無使用需求建議於「設定 → 遊戲 → 擷取」關閉背景錄影。"
    }

    if ($null -ne $osInfo.UptimeHours -and $osInfo.UptimeHours -ge 120) {
        & $addFinding "中" "系統狀態" "系統已連續開機超過 5 天未真正重新啟動 ($($osInfo.UptimeHours) 小時)" `
            "上次開機時間: $($osInfo.LastBootUpTime)" `
            "Windows 快速啟動 (Fast Startup) 在關機時不會清空核心驅動狀態，長時間未重啟可能造成驅動記憶體洩漏或 DWM 合成器異常。建議執行一次「重新啟動」。"
    }

    $sortedFindings = @($findings | Sort-Object SortOrder, Category, Title)

    return [PSCustomObject]@{
        SchemaVersion = "1.0"
        CollectedAt   = $startedAt.ToString("yyyy-MM-dd HH:mm:ss")
        SampleSeconds = [math]::Round($elapsedSec, 2)
        Environment   = [PSCustomObject]@{
            ComputerName        = $env:COMPUTERNAME
            UserName            = $env:USERNAME
            IsAdmin             = $isAdmin
            CimAvailable        = $cimAvailable
            VisibleProcessCount = $visibleProcessCount
            IsSandboxRestricted = $isSandboxRestricted
            TargetGameProcess   = $GameProcess
            Warnings            = @($warnings)
        }
        OS              = [PSCustomObject]$osInfo
        Power           = $powerInfo
        Cpu             = [PSCustomObject]$cpuSummary
        Memory          = [PSCustomObject]$memSummary
        VideoControllers = @($videoControllers)
        NvidiaGpus      = @($nvidiaGpus)
        GpuAdapterMemory = @($perfGpuAdapterMem)
        DiskPerformance = @($diskPerfSummary)
        LogicalDisks    = @($logicalDisks)
        NetworkTotalMBps = [math]::Round(($perfNetBytesPerSec / 1MB), 2)
        GamingSettings  = $gamingSettings
        RecentEvents    = $recentEvents
        TopProcesses    = [PSCustomObject]@{
            ByCpu           = $topCpu
            ByMemory        = $topMem
            ByDiskIo        = $topDisk
            ByGpu           = $topGpu
            ActiveCulprits  = $activeCulprits
            TargetGameMatch = $targetGameMatches
        }
        Findings        = $sortedFindings
        AiAnalysis      = [PSCustomObject]@{
            Summary          = ""
            LikelyRootCauses = @()
            ImmediateActions = @()
            LongTermTips     = @()
        }
    }
}
