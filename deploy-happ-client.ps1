<#
.SYNOPSIS
    Turnkey installer:
    1. Installs Happ 4.8.17 if missing
    2. Pre-configures Sing-box TUN + Per-App ONLY (by -Mode: chatgpt | claude | both) + SystemProxy=OFF + Inbounds HTTP=ON + Autostart
    3. Imports user's VPN subscription/key via happ://add/ and pauses so user connects first
    4. Checks/installs ChatGPT Desktop (for chatgpt|both) and checks Claude Desktop (for claude|both)
    5. Creates leak-proof Desktop shortcuts: 'AI-Browser (VPN)' & 'ChatGPT Web (VPN)' (profile AI-Browser) and/or 'Claude Web (VPN)' (profile Claude-Browser-VPN)
#>
param(
    [string]$SubUrl = "",
    [ValidateSet("chatgpt", "claude", "both")]
    [string]$Mode = "chatgpt",
    [switch]$SkipChatGptInstall,
    [switch]$SkipBrowserShortcut
)

$ErrorActionPreference = "Stop"

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-LocalPort([int]$Port, [int]$TimeoutMs = 200) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect("127.0.0.1", $Port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false) -and $client.Connected) {
            $client.EndConnect($iar)
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

if (-not (Test-IsAdmin)) {
    Write-Host "[!] Elevating to Administrator..." -ForegroundColor Yellow
    $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    if (-not [string]::IsNullOrWhiteSpace($SubUrl)) { $argList += " -SubUrl `"$SubUrl`"" }
    if (-not [string]::IsNullOrWhiteSpace($Mode))   { $argList += " -Mode `"$Mode`"" }
    if ($SkipChatGptInstall)    { $argList += " -SkipChatGptInstall" }
    if ($SkipBrowserShortcut) { $argList += " -SkipBrowserShortcut" }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
    exit 0
}

if ([string]::IsNullOrWhiteSpace($SubUrl)) {
    Write-Host "Paste VPN subscription URL or key (or press Enter to add manually in Happ):" -ForegroundColor Yellow
    $SubUrl = (Read-Host "VPN Key/URL").Trim()
}

Write-Host "`n=== [1/5] Checking OS & Cleaning stale test firewall rules ===" -ForegroundColor Cyan
$os = Get-CimInstance Win32_OperatingSystem
Write-Host "OS: $($os.Caption) (Build $($os.BuildNumber))"
Write-Host "Mode: $Mode"
Get-NetFirewallRule -DisplayName "KillSwitch_ChatGPT*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
Get-NetFirewallRule -DisplayName "KillSwitch_Test_NoAlias" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
Unregister-ScheduledTask -TaskName "KillSwitch_ChatGPT_Refresh" -Confirm:$false -ErrorAction SilentlyContinue
Remove-Item "C:\Tools\refresh-chatgpt-killswitch.ps1","C:\Tools\.chatgpt_killswitch_loc" -Force -ErrorAction SilentlyContinue

Write-Host "`n=== [2/5] Stopping conflicting VPN processes ===" -ForegroundColor Cyan
Stop-Service -Name "IncyTunnel" -Force -ErrorAction SilentlyContinue
Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -match "^(Happ|v2rayN|xray|sing-box|mihomo|incy|incy-worker)$"
} | ForEach-Object {
    Write-Host "Stopping $($_.ProcessName) (PID $($_.Id))..."
    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
}
Start-Sleep -Seconds 1

Write-Host "`n=== [3/5] Installing / Configuring Happ ===" -ForegroundColor Cyan
$happExe = "C:\Program Files\FlyFrogLLC\Happ\Happ.exe"
if (-not (Test-Path $happExe)) {
    $localSetup = Join-Path $PSScriptRoot "setup-Happ.x64.exe"
    if (Test-Path $localSetup) {
        Write-Host "Installing Happ from local installer ($localSetup)..."
        Start-Process $localSetup -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART" -Wait
    } else {
        $primaryUrl  = "https://storage.yandexcloud.net/happ-client-setup/win/setup-Happ.x64.exe"
        $fallbackUrl = "https://github.com/Happ-proxy/happ-desktop/releases/download/4.8.17/setup-Happ.x64.exe"
        $setupPath   = Join-Path $env:TEMP "setup-Happ.x64.exe"
        $downloaded  = $false

        Write-Host "Downloading Happ 4.8.17 (Yandex Cloud mirror)..."
        curl.exe -fL --retry 2 --connect-timeout 15 --max-time 300 $primaryUrl -o $setupPath
        if ($LASTEXITCODE -eq 0 -and (Test-Path $setupPath) -and (Get-Item $setupPath).Length -gt 10MB) {
            $downloaded = $true
        } else {
            Write-Host "[WARN] Yandex Cloud mirror failed, trying GitHub fallback..." -ForegroundColor Yellow
            Remove-Item $setupPath -Force -ErrorAction SilentlyContinue
            curl.exe -fL --retry 2 --connect-timeout 15 $fallbackUrl -o $setupPath
            if ($LASTEXITCODE -eq 0 -and (Test-Path $setupPath) -and (Get-Item $setupPath).Length -gt 10MB) {
                $downloaded = $true
            }
        }

        if ($downloaded) {
            Write-Host "Installing Happ silently..."
            Start-Process $setupPath -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART" -Wait
        } else {
            Write-Host "[ERROR] Failed to download Happ installer from both Yandex Cloud and GitHub." -ForegroundColor Red
        }
        Remove-Item $setupPath -Force -ErrorAction SilentlyContinue
    }
}

if (-not (Test-Path $happExe)) {
    Write-Host "[ERROR] Happ.exe not found after installation!" -ForegroundColor Red
    pause
    exit 1
}

function Write-QString([System.IO.BinaryWriter]$bw, [string]$s) {
    $utf16be = [System.Text.Encoding]::BigEndianUnicode.GetBytes($s)
    $lenBytes = [BitConverter]::GetBytes([uint32]$utf16be.Length)
    [Array]::Reverse($lenBytes)
    $bw.Write([byte[]]$lenBytes)
    $bw.Write([byte[]]$utf16be)
}

function New-HappAppListBytes([string[]]$Names) {
    $ms = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter($ms)
    $bw.Write([System.Text.Encoding]::ASCII.GetBytes("@Variant("))
    $bw.Write([byte[]](0,0,0,9))
    $cnt = [BitConverter]::GetBytes([uint32]$Names.Count)
    [Array]::Reverse($cnt)
    $bw.Write([byte[]]$cnt)
    foreach ($n in $Names) {
        $bw.Write([byte[]](0,0,0,8, 0,0,0,2))
        Write-QString $bw "matchMode"
        $bw.Write([byte[]](0,0,0,10))
        Write-QString $bw "name"
        Write-QString $bw "path"
        $bw.Write([byte[]](0,0,0,10))
        Write-QString $bw $n
    }
    $bw.Write([byte][char]')')
    $raw = $ms.ToArray()
    $out = New-Object byte[] ($raw.Length * 2)
    for ($i = 0; $i -lt $raw.Length; $i++) {
        $out[$i * 2] = $raw[$i]
        $out[$i * 2 + 1] = 0
    }
    return ,$out
}

$advReg = "HKCU:\Software\Happ\OrganizationDefaults\Preferences\AdvancedSettings"
$perReg = "HKCU:\Software\Happ\OrganizationDefaults\Preferences\TunnelSettings\PerAppProxy"
$inbReg = "HKCU:\Software\Happ\OrganizationDefaults\Preferences\Inbounds"
New-Item -Path $advReg -Force | Out-Null
New-Item -Path $perReg -Force | Out-Null
New-Item -Path $inbReg -Force | Out-Null

Set-ItemProperty -Path $advReg -Name "transportDefaultsV2" -Value "true"
Set-ItemProperty -Path $advReg -Name "systemProxy"         -Value "false"
Set-ItemProperty -Path $advReg -Name "tun"                 -Value "true"
Set-ItemProperty -Path $advReg -Name "localDns"            -Value "true"
Set-ItemProperty -Path $advReg -Name "tunProvider"         -Value "sing-box"
Set-ItemProperty -Path $inbReg -Name "httpEnabled"         -Value "true"

$perAppNames = @()
if ($Mode -in @("chatgpt", "both")) {
    $perAppNames += @("ChatGPT.exe", "Codex.exe", "codex.exe")
}
if ($Mode -in @("claude", "both")) {
    $perAppNames += @("Claude.exe", "claude.exe")
}
$perAppLabel = $perAppNames -join ", "

$appBytes = New-HappAppListBytes $perAppNames
Set-ItemProperty -Path $perReg -Name "enabled" -Value "true"
Set-ItemProperty -Path $perReg -Name "mode"    -Value 2
Set-ItemProperty -Path $perReg -Name "appList" -Value $appBytes -Type Binary
Remove-ItemProperty -Path $perReg -Name "iconCacheJson" -ErrorAction SilentlyContinue

Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "Happ" -Value "`"$happExe`""
Write-Host "Happ configured: Sing-box TUN, Per-App ONLY ($perAppLabel), SystemProxy=OFF." -ForegroundColor Green

if (-not [string]::IsNullOrWhiteSpace($SubUrl)) {
    Set-Clipboard -Value $SubUrl
    $deepLink = if ($SubUrl -match "^happ://") { $SubUrl } else { "happ://add/$SubUrl" }
    Write-Host "Launching Happ and importing subscription..." -ForegroundColor Green
    Start-Process $happExe -ArgumentList "`"$deepLink`""
} else {
    Start-Process $happExe
}

function Get-ChatGptPkg {
    $pkg = Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object { $_.Name -match "OpenAI\.Codex$|ChatGPT" } | Select-Object -First 1
    if (-not $pkg) {
        $pkg = Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.Name -match "OpenAI\.Codex$|ChatGPT" } | Select-Object -First 1
    }
    return $pkg
}

function Get-LatestChatGptMsixUrl {
    $fallback = "https://persistent.oaistatic.com/codex-app-prod/releases/26.1212.5555.0/ChatGPT-x64.msix"
    try {
        $dirs = @(Invoke-RestMethod "https://api.github.com/repos/microsoft/winget-pkgs/contents/manifests/o/OpenAI/ChatGPT" -TimeoutSec 10)
        $latest = ($dirs | Where-Object { $_.type -eq "dir" } | Sort-Object {
            $v = $null
            if ([version]::TryParse($_.name, [ref]$v)) { $v } else { [version]"0.0" }
        } -Descending | Select-Object -First 1).name
        if ($latest) {
            $yamlUrl = "https://raw.githubusercontent.com/microsoft/winget-pkgs/master/manifests/o/OpenAI/ChatGPT/$latest/OpenAI.ChatGPT.installer.yaml"
            $yaml = (Invoke-WebRequest $yamlUrl -UseBasicParsing -TimeoutSec 10).Content
            if ($yaml -match "InstallerUrl:\s*(https://\S+ChatGPT-x64\.msix)") {
                return $Matches[1]
            }
        }
    } catch { }
    return $fallback
}

Write-Host "`n=== [4/5] Checking / Installing Desktop apps ($Mode) ===" -ForegroundColor Cyan
if ($Mode -in @("chatgpt", "both")) {
    $chatPkg = Get-ChatGptPkg
    if (-not $chatPkg -and -not $SkipChatGptInstall) {
        if ([int]$os.BuildNumber -lt 19041) {
            Write-Host "[WARN] Windows build $($os.BuildNumber) < 19041. MSIX ChatGPT package is not supported; use ChatGPT Web (VPN) shortcut." -ForegroundColor Yellow
        } else {
            Write-Host ""
            Write-Host "ACTION REQUIRED BEFORE DOWNLOADING CHATGPT:" -ForegroundColor Yellow
            Write-Host "  In the Happ window, select 'Germany | AI' or 'USA | AI' (NOT Auto!) and click Connect." -ForegroundColor Yellow
            Read-Host "Press Enter once Happ is connected (or just Enter to try direct download)"

            $proxyArgs = @()
            if (Test-LocalPort 10808) {
                $proxyArgs = @("-x", "socks5h://127.0.0.1:10808")
                Write-Host "Downloading via Happ SOCKS5 (127.0.0.1:10808)..." -ForegroundColor Green
            } elseif (Test-LocalPort 10809) {
                $proxyArgs = @("-x", "http://127.0.0.1:10809")
                Write-Host "Downloading via Happ HTTP (127.0.0.1:10809)..." -ForegroundColor Green
            }

            $hasWinget = Get-Command winget -ErrorAction SilentlyContinue
            if ($hasWinget -and $proxyArgs.Count -eq 0) {
                Write-Host "Installing OpenAI.ChatGPT via winget..."
                winget install --id OpenAI.ChatGPT --exact --source winget --accept-package-agreements --accept-source-agreements
            } else {
                $msixUrl = Get-LatestChatGptMsixUrl
                $msixPath = Join-Path $env:TEMP "ChatGPT-x64.msix"
                Write-Host "Downloading latest ChatGPT MSIX: $msixUrl"
                & curl.exe -L @proxyArgs $msixUrl -o $msixPath
                try {
                    Add-AppxPackage -Path $msixPath -ErrorAction Stop
                } catch {
                    Write-Host "[ERROR] Add-AppxPackage failed: $($_.Exception.Message)" -ForegroundColor Red
                }
                Remove-Item $msixPath -Force -ErrorAction SilentlyContinue
            }
            $chatPkg = Get-ChatGptPkg
        }
    }

    if ($chatPkg) {
        Write-Host "Found ChatGPT package: $($chatPkg.Name) ($($chatPkg.PackageFamilyName))" -ForegroundColor Green
        CheckNetIsolation LoopbackExempt -a -n="$($chatPkg.PackageFamilyName)" | Out-Null
    }
}

if ($Mode -in @("claude", "both")) {
    $claudeExe = @(
        "$env:LOCALAPPDATA\AnthropicClaude\claude.exe",
        "$env:LOCALAPPDATA\Programs\claude\Claude.exe",
        "$env:LOCALAPPDATA\Programs\Claude\Claude.exe",
        "$env:ProgramFiles\Claude\Claude.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    $claudePkg = Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.Name -match "Claude" } | Select-Object -First 1

    if ($claudeExe) {
        Write-Host "Found Claude Desktop: $claudeExe" -ForegroundColor Green
    } elseif ($claudePkg) {
        Write-Host "Found Claude package: $($claudePkg.Name) ($($claudePkg.PackageFamilyName))" -ForegroundColor Green
        CheckNetIsolation LoopbackExempt -a -n="$($claudePkg.PackageFamilyName)" | Out-Null
    } else {
        Write-Host "Claude Desktop not found." -ForegroundColor Yellow
        Write-Host "  Install from: https://claude.ai/download"
        Write-Host "  Or via winget: winget install --id Anthropic.Claude --exact --source winget"
    }
    Write-Host "  [IMPORTANT for Claude Desktop] For 2 min of first login (OAuth), disable Per-App Proxy" -ForegroundColor Yellow
    Write-Host "  in Happ (full TUN) so RU IP doesn't leak. Then re-enable Per-App Proxy (Claude.exe/claude.exe already added)." -ForegroundColor Yellow
}

Write-Host "`n=== [5/5] Creating leak-proof VPN browser shortcuts ($Mode) ===" -ForegroundColor Cyan
$createdShortcuts = @()
if (-not $SkipBrowserShortcut) {
    $browserExe = @(
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Yandex\YandexBrowser\Application\browser.exe",
        "C:\Program Files (x86)\Yandex\YandexBrowser\Application\browser.exe",
        "$env:LOCALAPPDATA\Yandex\YandexBrowser\Application\browser.exe",
        "C:\Program Files\BraveSoftware\Brave-Browser\Application\brave.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1

    if (-not $browserExe) {
        $browserExe = @(
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe",
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe",
            "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\browser.exe",
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\browser.exe"
        ) | ForEach-Object {
            (Get-ItemProperty $_ -ErrorAction SilentlyContinue).'(default)'
        } | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    }
    if (-not $browserExe) {
        $browserExe = (Get-Process -Name "chrome","msedge","browser","brave" -ErrorAction SilentlyContinue | Select-Object -First 1).Path
    }

    if ($browserExe) {
        $desktop = [Environment]::GetFolderPath("Desktop")

        $proxyUrl = if (Test-LocalPort 10808) {
            "socks5://127.0.0.1:10808"
        } elseif (Test-LocalPort 10809) {
            "http://127.0.0.1:10809"
        } else {
            Write-Host "[WARN] Happ proxy port 10808/10809 not active yet; using socks5://127.0.0.1:10808 (requires Happ connected)." -ForegroundColor Yellow
            "socks5://127.0.0.1:10808"
        }

        $ws = New-Object -ComObject WScript.Shell
        Write-Host "Created Desktop shortcuts ($proxyUrl, strict proxy Kill Switch):" -ForegroundColor Green

        if ($Mode -in @("chatgpt", "both")) {
            $gptProfileDir = Join-Path $env:LOCALAPPDATA "AI-Browser"
            New-Item -ItemType Directory -Force $gptProfileDir | Out-Null
            $gptFlags = "--user-data-dir=`"$gptProfileDir`" --proxy-server=`"$proxyUrl`" --proxy-bypass-list=`"localhost;127.0.0.1`" --host-resolver-rules=`"MAP * ~NOTFOUND , EXCLUDE 127.0.0.1 , EXCLUDE localhost`" --no-first-run"

            $lnkBrowser = Join-Path $desktop "AI-Browser (VPN).lnk"
            $sc1 = $ws.CreateShortcut($lnkBrowser)
            $sc1.TargetPath   = $browserExe
            $sc1.Arguments    = "$gptFlags `"https://chatgpt.com`""
            $sc1.IconLocation = "$browserExe,0"
            $sc1.Save()

            $lnkApp = Join-Path $desktop "ChatGPT Web (VPN).lnk"
            $sc2 = $ws.CreateShortcut($lnkApp)
            $sc2.TargetPath   = $browserExe
            $sc2.Arguments    = "$gptFlags --app=`"https://chatgpt.com`""
            $sc2.IconLocation = "$browserExe,0"
            $sc2.Save()

            $createdShortcuts += @("AI-Browser (VPN)", "ChatGPT Web (VPN)")
            Write-Host "  - AI-Browser (VPN).lnk  (full browser for billing/email/OAuth, profile AI-Browser)"
            Write-Host "  - ChatGPT Web (VPN).lnk (clean standalone window, profile AI-Browser)"
        }

        if ($Mode -in @("claude", "both")) {
            $claudeProfileDir = Join-Path $env:LOCALAPPDATA "Claude-Browser-VPN"
            New-Item -ItemType Directory -Force $claudeProfileDir | Out-Null
            $claudeFlags = "--user-data-dir=`"$claudeProfileDir`" --proxy-server=`"$proxyUrl`" --proxy-bypass-list=`"localhost;127.0.0.1`" --host-resolver-rules=`"MAP * ~NOTFOUND , EXCLUDE 127.0.0.1 , EXCLUDE localhost`" --no-first-run"

            $lnkClaude = Join-Path $desktop "Claude Web (VPN).lnk"
            $sc3 = $ws.CreateShortcut($lnkClaude)
            $sc3.TargetPath   = $browserExe
            $sc3.Arguments    = "$claudeFlags --app=`"https://claude.ai`""
            $sc3.IconLocation = "$browserExe,0"
            $sc3.Save()

            $createdShortcuts += "Claude Web (VPN)"
            Write-Host "  - Claude Web (VPN).lnk  (clean Claude window, profile Claude-Browser-VPN)"
        }
    } else {
        Write-Host "[WARN] No Chromium browser (Chrome/Edge/Yandex/Brave) found for VPN shortcuts." -ForegroundColor Yellow
    }
}

$shortcutsSummary = if ($createdShortcuts.Count -gt 0) { $createdShortcuts -join ", " } else { "none" }
Write-Host "`n==================== DONE ====================" -ForegroundColor Green
Write-Host "Mode         : $Mode"
Write-Host "Happ         : Sing-box TUN + Per-App ONLY ($perAppLabel)"
Write-Host "Web Shortcuts: $shortcutsSummary -> strict proxy Kill Switch"
Write-Host ""
Write-Host "FINAL STEPS IN HAPP:" -ForegroundColor Yellow
Write-Host "  1) Select 'Germany | AI' or 'USA | AI' (NOT Auto!) and Connect"
Write-Host "  2) In Happ Settings -> Subscriptions: enable auto-connect on open (last server)"
if ($Mode -in @("chatgpt", "both")) {
    Write-Host "  3) ChatGPT Desktop first login: copy login URL from browser into 'AI-Browser (VPN)'"
}
if ($Mode -in @("claude", "both")) {
    Write-Host "  4) Claude Desktop first login: turn OFF Per-App Proxy for 2 min (full TUN) during OAuth, then turn it back ON"
}
pause
