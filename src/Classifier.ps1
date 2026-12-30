function Get-ProcessDatabase {
    param(
        [Parameter(Mandatory = $true)]
        [string]$DbPath
    )

    if (-not (Test-Path -LiteralPath $DbPath)) {
        throw "找不到處理程序知識庫檔案: $DbPath"
    }

    $jsonText = [System.IO.File]::ReadAllText($DbPath, [System.Text.Encoding]::UTF8)
    return ($jsonText | ConvertFrom-Json)
}

function Get-FileMetadataCached {
    param(
        [string]$ExePath,
        [hashtable]$Cache
    )

    if ([string]::IsNullOrWhiteSpace($ExePath)) {
        return $null
    }

    if ($Cache.ContainsKey($ExePath)) {
        return $Cache[$ExePath]
    }

    $meta = [PSCustomObject]@{
        Exists          = $false
        SignatureStatus = "Unknown"
        Signer          = ""
        FileDescription = ""
        ProductName     = ""
        CompanyName     = ""
        FileVersion     = ""
    }

    try {
        if (Test-Path -LiteralPath $ExePath -ErrorAction SilentlyContinue) {
            $meta.Exists = $true

            try {
                $sig = Get-AuthenticodeSignature -FilePath $ExePath -ErrorAction Stop
                $meta.SignatureStatus = [string]$sig.Status
                if ($null -ne $sig.SignerCertificate -and -not [string]::IsNullOrWhiteSpace($sig.SignerCertificate.Subject)) {
                    $subject = $sig.SignerCertificate.Subject
                    if ($subject -match 'CN=([^,]+)') {
                        $meta.Signer = $Matches[1].Trim('"')
                    } else {
                        $meta.Signer = $subject
                    }
                }
            } catch {
                $meta.SignatureStatus = "Error"
            }

            try {
                $ver = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($ExePath)
                if ($ver.FileDescription) { $meta.FileDescription = $ver.FileDescription.Trim() }
                if ($ver.ProductName)     { $meta.ProductName     = $ver.ProductName.Trim() }
                if ($ver.CompanyName)     { $meta.CompanyName     = $ver.CompanyName.Trim() }
                if ($ver.FileVersion)     { $meta.FileVersion     = $ver.FileVersion.Trim() }
            } catch {
                # 忽略無法讀取版本資訊的檔案
            }
        }
    } catch {
        # 權限不足或路徑無法存取
    }

    $Cache[$ExePath] = $meta
    return $meta
}

function Resolve-WindowsSystemPath {
    param([string]$RawPath)
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return "" }
    $p = $RawPath.Trim().Trim('"')
    $p = [Environment]::ExpandEnvironmentVariables($p)
    if ($p -match '^\\SystemRoot\\(.+)$') {
        $p = Join-Path $env:SystemRoot $Matches[1]
    } elseif ($p -match '^system32\\(.+)$') {
        $p = Join-Path (Join-Path $env:SystemRoot "System32") $Matches[1]
    }
    return $p
}

function Get-RunningServicesByPid {
    param([hashtable]$FileCache)

    $map = @{}
    try {
        $services = Get-CimInstance -ClassName Win32_Service -Filter "State='Running'" -ErrorAction Stop
        foreach ($svc in $services) {
            $procId = [int]$svc.ProcessId
            if ($procId -le 0) { continue }

            $svcName = [string]$svc.Name
            $baseSvcName = $svcName -replace '_[0-9a-fA-F]{4,}$', ''
            $displayName = [string]$svc.DisplayName
            $dllRaw = ""

            $regCandidates = @(
                "HKLM:\SYSTEM\CurrentControlSet\Services\$svcName\Parameters",
                "HKLM:\SYSTEM\CurrentControlSet\Services\$svcName"
            )
            if ($baseSvcName -ne $svcName) {
                $regCandidates += "HKLM:\SYSTEM\CurrentControlSet\Services\$baseSvcName\Parameters"
                $regCandidates += "HKLM:\SYSTEM\CurrentControlSet\Services\$baseSvcName"
            }

            foreach ($regPath in $regCandidates) {
                try {
                    $prop = Get-ItemProperty -Path $regPath -Name "ServiceDll" -ErrorAction SilentlyContinue
                    if ($null -ne $prop -and -not [string]::IsNullOrWhiteSpace($prop.ServiceDll)) {
                        $dllRaw = [string]$prop.ServiceDll
                        break
                    }
                } catch {
                    # 忽略無權限讀取的登錄檔機碼
                }
            }

            $dllPath = Resolve-WindowsSystemPath -RawPath $dllRaw
            $dllMeta = if (-not [string]::IsNullOrWhiteSpace($dllPath)) {
                Get-FileMetadataCached -ExePath $dllPath -Cache $FileCache
            } else {
                $null
            }

            if (-not $map.ContainsKey($procId)) {
                $map[$procId] = New-Object System.Collections.Generic.List[PSCustomObject]
            }

            $map[$procId].Add([PSCustomObject]@{
                ServiceName        = $svcName
                DisplayName        = $displayName
                Description        = [string]$svc.Description
                PathName           = [string]$svc.PathName
                ServiceDll         = $dllPath
                DllExists          = if ($dllMeta) { $dllMeta.Exists } else { $false }
                DllSignatureStatus = if ($dllMeta) { $dllMeta.SignatureStatus } else { "N/A" }
                DllSigner          = if ($dllMeta) { $dllMeta.Signer } else { "" }
                DllDescription     = if ($dllMeta) { $dllMeta.FileDescription } else { "" }
            })
        }
    } catch {
        # 若無 CIM 權限則略過
    }
    return $map
}

function Get-NetworkConnectionsByPid {
    $map = @{}
    try {
        $conns = Get-NetTCPConnection -ErrorAction Stop | Where-Object {
            $_.State -eq 'Established' -or $_.State -eq 'Listen'
        }
        foreach ($c in $conns) {
            $procId = [int]$c.OwningProcess
            if (-not $map.ContainsKey($procId)) {
                $map[$procId] = New-Object System.Collections.Generic.List[string]
            }
            if ($c.State -eq 'Listen') {
                $entry = "LISTEN :$($c.LocalPort)"
            } else {
                $entry = "CONN -> $($c.RemoteAddress):$($c.RemotePort)"
            }
            if (-not $map[$procId].Contains($entry) -and $map[$procId].Count -lt 5) {
                $map[$procId].Add($entry)
            }
        }
    } catch {
        # 若無權限或環境不支援 Get-NetTCPConnection 則略過
    }
    return $map
}

function Test-IsTrustedPublisher {
    param(
        [string]$Signer,
        [string[]]$TrustedPublishers
    )
    if ([string]::IsNullOrWhiteSpace($Signer)) {
        return $false
    }
    foreach ($pub in $TrustedPublishers) {
        if ($Signer -like "*$pub*") {
            return $true
        }
    }
    return $false
}

function Get-ProcessPurposeDescription {
    param(
        [string]$NameLower,
        [PSCustomObject]$KnownInfo,
        [PSCustomObject]$Meta,
        [string]$ExePath,
        [string]$RiskLevel
    )

    if ($null -ne $KnownInfo -and -not [string]::IsNullOrWhiteSpace($KnownInfo.purpose)) {
        return $KnownInfo.purpose
    }

    if ($null -ne $Meta) {
        $desc = $Meta.FileDescription
        $prod = $Meta.ProductName
        $comp = $Meta.CompanyName
        $signer = $Meta.Signer

        $labelParts = @()
        if (-not [string]::IsNullOrWhiteSpace($prod)) { $labelParts += $prod }
        if (-not [string]::IsNullOrWhiteSpace($desc) -and $desc -ne $prod) { $labelParts += $desc }

        $owner = if (-not [string]::IsNullOrWhiteSpace($comp)) { $comp } elseif (-not [string]::IsNullOrWhiteSpace($signer)) { $signer } else { "" }

        if ($labelParts.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($owner)) {
            return "由「$owner」提供的應用程式元件（$($labelParts -join ' - ')）。"
        } elseif ($labelParts.Count -gt 0) {
            return "應用程式元件：$($labelParts -join ' - ')。"
        } elseif (-not [string]::IsNullOrWhiteSpace($owner)) {
            return "由「$owner」簽署或發行的執行檔，但檔案未提供詳細功能說明。"
        }
    }

    if ([string]::IsNullOrWhiteSpace($ExePath)) {
        return "系統未回傳執行檔路徑（可能為受保護的系統程序、已結束程序或缺乏存取權限），無法確認具體用途。"
    }

    if ($RiskLevel -eq "惡意") {
        return "偵測到高風險特徵的可疑執行程序，可能用於未經授權的系統存取、資料竊取或資源濫用。"
    }

    return "未收錄於內建知識庫且缺乏完整產品說明的執行程式，建議人工確認其來源與用途。"
}

function Get-RunningProcessesNormalized {
    try {
        $cimProcs = Get-CimInstance -ClassName Win32_Process -ErrorAction Stop
        $list = New-Object System.Collections.Generic.List[PSCustomObject]
        foreach ($p in $cimProcs) {
            $list.Add([PSCustomObject]@{
                ProcessId       = [int]$p.ProcessId
                ParentProcessId = [int]$p.ParentProcessId
                Name            = [string]$p.Name
                ExecutablePath  = [string]$p.ExecutablePath
                CommandLine     = [string]$p.CommandLine
                WorkingSetSize  = [double]$p.WorkingSetSize
            })
        }
        return $list
    } catch {
        Write-Warning "無法透過 CIM (Win32_Process) 取得完整程序資訊，已自動切換為標準 .NET Process 列舉模式。"
        $dotNetProcs = [System.Diagnostics.Process]::GetProcesses()
        $list = New-Object System.Collections.Generic.List[PSCustomObject]
        $noExeNames = @("idle", "system", "registry", "memory compression")

        foreach ($p in $dotNetProcs) {
            $exePath = ""
            try {
                if ($null -ne $p.MainModule) {
                    $exePath = [string]$p.MainModule.FileName
                }
            } catch {
                # 受保護程序無法讀取 MainModule
            }

            $rawName = [string]$p.ProcessName
            $normName = if ($rawName.ToLower() -eq "idle") {
                "System Idle Process"
            } elseif ($noExeNames -contains $rawName.ToLower()) {
                $rawName
            } elseif (-not [string]::IsNullOrWhiteSpace($exePath)) {
                [System.IO.Path]::GetFileName($exePath)
            } elseif ($rawName -notlike "*.exe") {
                "$rawName.exe"
            } else {
                $rawName
            }

            $list.Add([PSCustomObject]@{
                ProcessId       = [int]$p.Id
                ParentProcessId = 0
                Name            = $normName
                ExecutablePath  = $exePath
                CommandLine     = ""
                WorkingSetSize  = [double]$p.WorkingSet64
            })
        }
        return $list
    }
}

function Invoke-ProcessSecurityScan {
    param(
        [Parameter(Mandatory = $true)]
        [string]$DbPath,
        [switch]$IncludeCommandLine
    )

    $db = Get-ProcessDatabase -DbPath $DbPath
    $fileCache = @{}
    $netMap = Get-NetworkConnectionsByPid
    $servicesByPid = Get-RunningServicesByPid -FileCache $fileCache

    $trustedPublishers = @($db.trusted_publishers)
    $maliciousNames = @($db.malicious_process_names | ForEach-Object { $_.ToLower() })
    $cmdlinePatterns = @($db.suspicious_cmdline_patterns)

    $systemOnlyMap = @{}
    foreach ($prop in $db.system_only_processes.PSObject.Properties) {
        $systemOnlyMap[$prop.Name.ToLower()] = $prop.Value.ToLower()
    }

    $knownMap = @{}
    foreach ($prop in $db.known_processes.PSObject.Properties) {
        $knownMap[$prop.Name.ToLower()] = $prop.Value
    }

    $knownServiceMap = @{}
    if ($db.PSObject.Properties["known_services"] -and $null -ne $db.known_services) {
        foreach ($prop in $db.known_services.PSObject.Properties) {
            $knownServiceMap[$prop.Name.ToLower()] = [string]$prop.Value
        }
    }

    $knownSvchostGroupMap = @{}
    if ($db.PSObject.Properties["known_svchost_groups"] -and $null -ne $db.known_svchost_groups) {
        foreach ($prop in $db.known_svchost_groups.PSObject.Properties) {
            $knownSvchostGroupMap[$prop.Name.ToLower()] = [string]$prop.Value
        }
    }

    $processes = Get-RunningProcessesNormalized
    $results = New-Object System.Collections.Generic.List[PSCustomObject]

    $kernelVirtualNames = @("system idle process", "system", "registry", "memory compression")

    foreach ($proc in $processes) {
        $procId = [int]$proc.ProcessId
        $name = [string]$proc.Name
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $nameLower = $name.ToLower()
        $exePath = [string]$proc.ExecutablePath
        $exePathLower = if ($exePath) { $exePath.ToLower() } else { "" }
        $cmdLine = if ($IncludeCommandLine -and $proc.CommandLine) { [string]$proc.CommandLine } elseif ($proc.CommandLine) { [string]$proc.CommandLine } else { "" }

        $memMB = [math]::Round(([double]$proc.WorkingSetSize / 1MB), 1)
        $meta = Get-FileMetadataCached -ExePath $exePath -Cache $fileCache
        $knownInfo = if ($knownMap.ContainsKey($nameLower)) { $knownMap[$nameLower] } else { $null }
        $category = if ($null -ne $knownInfo -and $knownInfo.category) { $knownInfo.category } else { "未分類" }

        $netSummary = if ($netMap.ContainsKey($procId)) { ($netMap[$procId] -join "; ") } else { "無活動連線" }

        $riskLevel = "不明"
        $sortOrder = 2
        $reasons = New-Object System.Collections.Generic.List[string]

        $isKernelVirtual = ($procId -eq 0 -or $procId -eq 4 -or $kernelVirtualNames -contains $nameLower)
        $isInWindowsDir = ($exePathLower -like "c:\windows\*")
        $isInProgramFiles = ($exePathLower -like "c:\program files\*" -or $exePathLower -like "c:\program files (x86)\*" -or $exePathLower -like "c:\program files\windowsapps\*")
        $isInHighRiskDir = ($exePathLower -match '\\temp\\|\\users\\public\\|\\\$recycle\.bin\\|\\appdata\\local\\temp\\')

        $sigStatus = if ($meta) { $meta.SignatureStatus } else { "N/A" }
        $signer = if ($meta) { $meta.Signer } else { "" }
        $isTrustedSigner = Test-IsTrustedPublisher -Signer $signer -TrustedPublishers $trustedPublishers

        $hostedServices = if ($servicesByPid.ContainsKey($procId)) { @($servicesByPid[$procId]) } else { @() }
        $hostedSvcSummary = ""
        $hasUnverifiedServiceDll = $false
        $allServiceDllsTrusted = $false

        # 1. 檢查惡意規則
        $isMalicious = $false

        if ($null -ne $hostedServices -and $hostedServices.Count -gt 0) {
            $svcSummaryParts = New-Object System.Collections.Generic.List[string]
            $dllTrustedCount = 0
            $dllCheckedCount = 0

            foreach ($svc in $hostedServices) {
                $svcLabel = if ($svc.DisplayName -and $svc.DisplayName -ne $svc.ServiceName) {
                    "$($svc.ServiceName) ($($svc.DisplayName))"
                } else {
                    $svc.ServiceName
                }

                if (-not [string]::IsNullOrWhiteSpace($svc.ServiceDll)) {
                    $dllCheckedCount++
                    $dllLower = $svc.ServiceDll.ToLower()
                    $dllTrusted = Test-IsTrustedPublisher -Signer $svc.DllSigner -TrustedPublishers $trustedPublishers
                    $dllInWin = ($dllLower -like "c:\windows\*")
                    $dllHighRisk = ($dllLower -match '\\temp\\|\\users\\|\\appdata\\|\\programdata\\|\\\$recycle\.bin\\')

                    $svcSummaryParts.Add("$svcLabel -> $($svc.ServiceDll) [$($svc.DllSignatureStatus)]")

                    if ($svc.DllSignatureStatus -eq "HashMismatch" -or $svc.DllSignatureStatus -eq "NotTrusted") {
                        $isMalicious = $true
                        $reasons.Add("承載的 Windows 服務 [$($svc.ServiceName)] 之 ServiceDll ($($svc.ServiceDll)) 數位簽章異常 ($($svc.DllSignatureStatus))")
                    } elseif ($dllHighRisk -and $svc.DllSignatureStatus -eq "NotSigned") {
                        $isMalicious = $true
                        $reasons.Add("疑似惡意 Windows 服務！[$($svc.ServiceName)] 透過 $name 載入高風險路徑的未簽署 DLL：$($svc.ServiceDll)")
                    } elseif ($svc.DllSignatureStatus -eq "Valid" -and ($dllTrusted -or $dllInWin)) {
                        $dllTrustedCount++
                    } else {
                        $hasUnverifiedServiceDll = $true
                        $reasons.Add("承載的 Windows 服務 [$($svc.ServiceName)] 之 ServiceDll ($($svc.ServiceDll)) 簽章狀態為 $($svc.DllSignatureStatus)，建議確認來源")
                    }
                } else {
                    $svcSummaryParts.Add("$svcLabel -> $($svc.PathName)")
                }
            }

            $hostedSvcSummary = ($svcSummaryParts -join " | ")
            if ($dllCheckedCount -gt 0 -and $dllCheckedCount -eq $dllTrustedCount -and -not $hasUnverifiedServiceDll) {
                $allServiceDllsTrusted = $true
            }
        }

        if ($maliciousNames -contains $nameLower) {
            $isMalicious = $true
            $reasons.Add("程式名稱符合已知高風險/惡意工具清單 ($name)")
        }

        if ($systemOnlyMap.ContainsKey($nameLower) -and -not [string]::IsNullOrWhiteSpace($exePathLower)) {
            $expectedPrefix = $systemOnlyMap[$nameLower]
            $isLegitSysWow64 = ($expectedPrefix -eq "c:\windows\system32" -and $exePathLower.StartsWith("c:\windows\syswow64\") -and $sigStatus -eq "Valid" -and $isTrustedSigner)
            if (-not $exePathLower.StartsWith($expectedPrefix) -and -not $isLegitSysWow64) {
                $isMalicious = $true
                $reasons.Add("疑似偽裝系統核心程序！$name 應位於 $expectedPrefix，實際路徑為 $exePath")
            }
        }

        if ($sigStatus -eq "HashMismatch" -or $sigStatus -eq "NotTrusted") {
            $isMalicious = $true
            $reasons.Add("數位簽章驗證異常 ($sigStatus)，檔案可能遭到竄改或使用不受信任憑證")
        }

        if (-not [string]::IsNullOrWhiteSpace($cmdLine)) {
            foreach ($pat in $cmdlinePatterns) {
                if ($cmdLine -match $pat.pattern) {
                    $isMalicious = $true
                    $reasons.Add($pat.reason)
                }
            }
        }

        if ($isInHighRiskDir -and $sigStatus -eq "NotSigned") {
            $isMalicious = $true
            $reasons.Add("未簽署的執行檔直接從高風險暫存或公用目錄執行")
        }

        if ($isMalicious) {
            $riskLevel = "惡意"
            $sortOrder = 1
        } elseif ($hasUnverifiedServiceDll) {
            $riskLevel = "不明"
            $sortOrder = 2
        } elseif ($allServiceDllsTrusted) {
            $riskLevel = "正常"
            $sortOrder = 3
            $svcListNames = ($hostedServices | ForEach-Object { $_.ServiceName }) -join ", "
            $reasons.Add("已驗證承載服務 ($svcListNames) 的 ServiceDll 皆具備受信任數位簽章")
        } elseif ($isKernelVirtual) {
            $riskLevel = "正常"
            $sortOrder = 3
            $reasons.Add("Windows 系統核心或記憶體虛擬程序")
        } elseif ($sigStatus -eq "Valid" -and ($isTrustedSigner -or $isInWindowsDir -or $isInProgramFiles)) {
            $riskLevel = "正常"
            $sortOrder = 3
            if ($isTrustedSigner) {
                $reasons.Add("具備受信任發行者數位簽章 ($signer)")
            } else {
                $reasons.Add("位於系統/標準安裝目錄且數位簽章有效 ($signer)")
            }
        } elseif ($null -ne $knownInfo -and ($isInWindowsDir -or $isInProgramFiles)) {
            $riskLevel = "正常"
            $sortOrder = 3
            $reasons.Add("符合內建已知安全程式且位於標準系統/安裝目錄")
        } else {
            $riskLevel = "不明"
            $sortOrder = 2

            if ([string]::IsNullOrWhiteSpace($exePath)) {
                $reasons.Add("無法取得執行檔路徑（可能受系統權限保護或程序已快速結束）")
            } elseif ($meta -and -not $meta.Exists) {
                $reasons.Add("執行檔路徑在磁碟上已不存在或無法存取")
            } elseif ($sigStatus -eq "NotSigned") {
                $reasons.Add("執行檔沒有數位簽章，且未收錄於已知安全清單")
            } elseif ($sigStatus -eq "Valid" -and -not $isTrustedSigner) {
                $reasons.Add("雖具數位簽章 ($signer)，但發行者不在預設信任清單且位於非標準安裝目錄")
            } else {
                $reasons.Add("數位簽章狀態為 $sigStatus，無法完全確認其安全性")
            }
        }

        $purpose = Get-ProcessPurposeDescription -NameLower $nameLower -KnownInfo $knownInfo -Meta $meta -ExePath $exePath -RiskLevel $riskLevel
        if ($null -ne $hostedServices -and $hostedServices.Count -gt 0) {
            $svcPurposeParts = New-Object System.Collections.Generic.List[string]
            foreach ($svc in $hostedServices) {
                $baseKey = ($svc.ServiceName -replace '_[0-9a-fA-F]{4,}$', '').ToLower()
                $svcLabel = if ($svc.DisplayName -and $svc.DisplayName -ne $svc.ServiceName) {
                    "$($svc.ServiceName)（$($svc.DisplayName)）"
                } else {
                    $svc.ServiceName
                }
                $svcDesc = ""
                if ($knownServiceMap.ContainsKey($baseKey)) {
                    $svcDesc = $knownServiceMap[$baseKey]
                } elseif (-not [string]::IsNullOrWhiteSpace($svc.Description)) {
                    $svcDesc = $svc.Description.Trim()
                } elseif (-not [string]::IsNullOrWhiteSpace($svc.DllDescription)) {
                    $svcDesc = $svc.DllDescription.Trim()
                }
                if (-not [string]::IsNullOrWhiteSpace($svcDesc)) {
                    $svcPurposeParts.Add("$svcLabel：$svcDesc")
                } else {
                    $svcPurposeParts.Add($svcLabel)
                }
            }
            if ($nameLower -eq "svchost.exe") {
                $purpose = "Windows 服務主機，承載服務 → " + ($svcPurposeParts -join " / ")
            } else {
                $purpose = "$purpose（承載 Windows 服務：" + ($svcPurposeParts -join " / ") + "）"
            }
        } elseif ($nameLower -eq "svchost.exe" -and -not [string]::IsNullOrWhiteSpace($cmdLine)) {
            if ($cmdLine -match '-s\s+([^\s"]+)') {
                $rawSvc = $Matches[1]
                $baseKey = ($rawSvc -replace '_[0-9a-fA-F]{4,}$', '').ToLower()
                if ($knownServiceMap.ContainsKey($baseKey)) {
                    $purpose = "Windows 服務主機，承載服務 [$rawSvc]：$($knownServiceMap[$baseKey])"
                } else {
                    $purpose = "Windows 服務主機，承載服務 [$rawSvc]（依命令列 -s 參數識別）。"
                }
            } elseif ($cmdLine -match '-k\s+([^\s"]+)') {
                $rawGrp = $Matches[1]
                $grpKey = $rawGrp.ToLower()
                if ($knownSvchostGroupMap.ContainsKey($grpKey)) {
                    $purpose = "Windows 服務主機（服務群組 -k $rawGrp）：$($knownSvchostGroupMap[$grpKey])。"
                } else {
                    $purpose = "Windows 服務主機，承載服務群組 [$rawGrp]（共享服務主機程序）。"
                }
            }
        }

        $displayCmd = ""
        if ($IncludeCommandLine -and -not [string]::IsNullOrWhiteSpace($cmdLine)) {
            $displayCmd = $cmdLine
        }

        $results.Add([PSCustomObject]@{
            SortOrder       = $sortOrder
            RiskLevel       = $riskLevel
            ProcessId       = $procId
            ParentProcessId = [int]$proc.ParentProcessId
            Name            = $name
            Category        = $category
            Purpose         = $purpose
            Reason          = ($reasons -join "；")
            SignatureStatus = $sigStatus
            Signer          = if ($signer) { $signer } else { "無" }
            ExecutablePath  = if ($exePath) { $exePath } else { "無法取得" }
            CommandLine     = $displayCmd
            HostedServices  = $hostedSvcSummary
            MemoryMB        = $memMB
            Network         = $netSummary
        })
    }

    # 嚴格依照 "惡意" (1) -> "不明" (2) -> "正常" (3) 排列，同等級依記憶體或名稱排序
    $sorted = $results | Sort-Object SortOrder, @{ Expression = "MemoryMB"; Descending = $true }, Name
    return $sorted
}
