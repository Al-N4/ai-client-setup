<#
.SYNOPSIS
    Turnkey installer:
    1. Installs Happ 4.8.17 if missing
    2. Pre-configures Sing-box TUN + Per-App ONLY (ChatGPT.exe, Codex.exe, codex.exe by name) + SystemProxy=OFF + Inbounds HTTP=ON + Autostart
    3. Imports user's VPN subscription/key via happ://add/ and pauses so user connects first
    4. Installs latest official ChatGPT Desktop (winget or dynamically resolved latest ChatGPT-x64.msix) + LoopbackExempt
    5. Creates leak-proof Desktop shortcuts: 'AI-Browser (VPN)' (full browser) & 'ChatGPT Web (VPN)' (app window), both locked to Happ local proxy
#>
param(
    [string]$SubUrl = "",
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

$appBytes = New-HappAppListBytes @("ChatGPT.exe", "Codex.exe", "codex.exe")
Set-ItemProperty -Path $perReg -Name "enabled" -Value "true"
Set-ItemProperty -Path $perReg -Name "mode"    -Value 2
Set-ItemProperty -Path $perReg -Name "appList" -Value $appBytes -Type Binary
Remove-ItemProperty -Path $perReg -Name "iconCacheJson" -ErrorAction SilentlyContinue

Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "Happ" -Value "`"$happExe`""
Write-Host "Happ configured: Sing-box TUN, Per-App ONLY (ChatGPT.exe, Codex.exe, codex.exe), SystemProxy=OFF." -ForegroundColor Green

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

Write-Host "`n=== [4/5] Checking / Installing ChatGPT Desktop ===" -ForegroundColor Cyan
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

Write-Host "`n=== [5/5] Creating leak-proof AI-Browser & ChatGPT Web shortcuts ===" -ForegroundColor Cyan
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
        $profileDir = Join-Path $env:LOCALAPPDATA "AI-Browser"
        New-Item -ItemType Directory -Force $profileDir | Out-Null
        $desktop = [Environment]::GetFolderPath("Desktop")

        $proxyUrl = if (Test-LocalPort 10808) {
            "socks5://127.0.0.1:10808"
        } elseif (Test-LocalPort 10809) {
            "http://127.0.0.1:10809"
        } else {
            Write-Host "[WARN] Happ proxy port 10808/10809 not active yet; using socks5://127.0.0.1:10808 (requires Happ connected)." -ForegroundColor Yellow
            "socks5://127.0.0.1:10808"
        }

        $commonFlags = "--user-data-dir=`"$profileDir`" --proxy-server=`"$proxyUrl`" --proxy-bypass-list=`"localhost;127.0.0.1`" --host-resolver-rules=`"MAP * ~NOTFOUND , EXCLUDE 127.0.0.1 , EXCLUDE localhost`" --no-first-run"
        $ws = New-Object -ComObject WScript.Shell

        $lnkBrowser = Join-Path $desktop "AI-Browser (VPN).lnk"
        $sc1 = $ws.CreateShortcut($lnkBrowser)
        $sc1.TargetPath   = $browserExe
        $sc1.Arguments    = "$commonFlags `"https://chatgpt.com`""
        $sc1.IconLocation = "$browserExe,0"
        $sc1.Save()

        $lnkApp = Join-Path $desktop "ChatGPT Web (VPN).lnk"
        $sc2 = $ws.CreateShortcut($lnkApp)
        $sc2.TargetPath   = $browserExe
        $sc2.Arguments    = "$commonFlags --app=`"https://chatgpt.com`""
        $sc2.IconLocation = "$browserExe,0"
        $sc2.Save()

        Write-Host "Created Desktop shortcuts ($proxyUrl, strict proxy Kill Switch):" -ForegroundColor Green
        Write-Host "  - AI-Browser (VPN).lnk  (full browser for billing/email/OAuth)"
        Write-Host "  - ChatGPT Web (VPN).lnk (clean standalone window)"
    } else {
        Write-Host "[WARN] No Chromium browser (Chrome/Edge/Yandex/Brave) found for AI-Browser shortcuts." -ForegroundColor Yellow
    }
}

Write-Host "`n==================== DONE ====================" -ForegroundColor Green
Write-Host "Happ         : Sing-box TUN + Per-App ONLY (ChatGPT.exe, Codex.exe, codex.exe)"
Write-Host "Web Shortcuts: AI-Browser (VPN) + ChatGPT Web (VPN) -> strict proxy Kill Switch"
Write-Host ""
Write-Host "FINAL STEPS IN HAPP:" -ForegroundColor Yellow
Write-Host "  1) Select 'Germany | AI' or 'USA | AI' (NOT Auto!) and Connect"
Write-Host "  2) In Happ Settings -> Subscriptions: enable auto-connect on open (last server)"
Write-Host "  3) For first ChatGPT Desktop login: copy login URL from browser into 'AI-Browser (VPN)'"
pause
