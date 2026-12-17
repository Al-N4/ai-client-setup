<#
.SYNOPSIS
    Turnkey installer:
    1. Installs Happ 4.8.17 if missing
    2. Pre-configures Sing-box TUN + Per-App ONLY (ChatGPT.exe, Codex.exe, codex.exe by name) + SystemProxy=OFF + Autostart
    3. Imports user's VPN subscription/key via happ://add/ and lets user connect first (so ChatGPT downloads over VPN if ISP throttles oaistatic.com)
    4. Installs latest official ChatGPT Desktop (winget or dynamically resolved latest ChatGPT-x64.msix from microsoft/winget-pkgs)
    5. Installs Per-App Windows Firewall Kill Switch (verified AppContainer SID)
    6. Creates isolated Desktop shortcut 'AI-Browser (VPN)' (Chrome / Edge / Yandex / Brave)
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

Write-Host "`n=== [1/6] Checking OS & Physical Network Adapters ===" -ForegroundColor Cyan
$os = Get-CimInstance Win32_OperatingSystem
Write-Host "OS: $($os.Caption) (Build $($os.BuildNumber))"

$physAdapters = Get-NetAdapter | Where-Object {
    $_.Status -eq "Up" -and
    $_.InterfaceDescription -notmatch "Wintun|sing|tun|WireGuard|TAP|VPN|Virtual|Hyper-V|Loopback|Meta|Happ"
} | Select-Object -ExpandProperty Name

if (-not $physAdapters) {
    Write-Host "[ERROR] No active physical network adapter found!" -ForegroundColor Red
    pause
    exit 1
}
Write-Host "Physical adapter(s) for Kill Switch: $($physAdapters -join ', ')" -ForegroundColor Green

Write-Host "`n=== [2/6] Stopping conflicting VPN processes ===" -ForegroundColor Cyan
Stop-Service -Name "IncyTunnel" -Force -ErrorAction SilentlyContinue
Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -match "^(Happ|v2rayN|xray|sing-box|mihomo|incy|incy-worker)$"
} | ForEach-Object {
    Write-Host "Stopping $($_.ProcessName) (PID $($_.Id))..."
    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
}
Start-Sleep -Seconds 1

Write-Host "`n=== [3/6] Installing / Configuring Happ ===" -ForegroundColor Cyan
$happExe = "C:\Program Files\FlyFrogLLC\Happ\Happ.exe"
if (-not (Test-Path $happExe)) {
    $setupUrl  = "https://github.com/Happ-proxy/happ-desktop/releases/download/4.8.17/setup-Happ.x64.exe"
    $setupPath = Join-Path $env:TEMP "setup-Happ.x64.exe"
    Write-Host "Downloading Happ 4.8.17..."
    curl.exe -L $setupUrl -o $setupPath
    Write-Host "Installing Happ silently..."
    Start-Process $setupPath -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART" -Wait
    Remove-Item $setupPath -Force -ErrorAction SilentlyContinue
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

Write-Host "`n=== [4/6] Checking / Installing ChatGPT Desktop ===" -ForegroundColor Cyan
$chatPkg = Get-ChatGptPkg
if (-not $chatPkg -and -not $SkipChatGptInstall) {
    if ([int]$os.BuildNumber -lt 19041) {
        Write-Host "[WARN] Windows build $($os.BuildNumber) < 19041. MSIX ChatGPT package is not supported; use AI-Browser shortcut." -ForegroundColor Yellow
    } else {
        Write-Host ""
        Write-Host "ACTION REQUIRED BEFORE DOWNLOADING CHATGPT:" -ForegroundColor Yellow
        Write-Host "  In the Happ window, select 'Germany | AI' or 'USA | AI' (NOT Auto!) and click Connect." -ForegroundColor Yellow
        Read-Host "Press Enter once Happ is connected (or just Enter to try direct download)"

        $proxyArgs = @()
        if (Test-NetConnection 127.0.0.1 -Port 10808 -InformationLevel Quiet -WarningAction SilentlyContinue) {
            $proxyArgs = @("-x", "socks5h://127.0.0.1:10808")
            Write-Host "Downloading via Happ SOCKS5 (127.0.0.1:10808)..." -ForegroundColor Green
        } elseif (Test-NetConnection 127.0.0.1 -Port 10809 -InformationLevel Quiet -WarningAction SilentlyContinue) {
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

function Get-AppContainerSid([string]$PackageFamilyName) {
    $mapPath = "HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppContainer\Mappings"
    $hit = Get-ChildItem $mapPath -ErrorAction SilentlyContinue | Where-Object {
        (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).Moniker -eq $PackageFamilyName
    } | Select-Object -First 1
    if ($hit) { return $hit.PSChildName }

    $out = (CheckNetIsolation LoopbackExempt -s) -join "`n"
    $escaped = [regex]::Escape($PackageFamilyName)
    if ($out -match "(?is)$escaped\s+SID:\s*(S-1-15-2-[0-9-]+)") {
        return $Matches[1]
    }
    return $null
}

Write-Host "`n=== [5/6] Installing Per-App Kill Switch (Windows Firewall) ===" -ForegroundColor Cyan
Get-NetFirewallRule -DisplayName "KillSwitch_ChatGPT*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
if ($chatPkg) {
    $pkgFamily = $chatPkg.PackageFamilyName
    $pkgLoc    = $chatPkg.InstallLocation
    Write-Host "Found ChatGPT package: $($chatPkg.Name) ($pkgFamily)" -ForegroundColor Green
    CheckNetIsolation LoopbackExempt -a -n="$pkgFamily" | Out-Null

    $pkgSid = Get-AppContainerSid $pkgFamily
    if (-not $pkgSid) {
        Write-Host "Initializing ChatGPT AppContainer SID..."
        Start-Process "explorer.exe" "shell:AppsFolder\$pkgFamily!App" -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 4
        Get-Process -Name "ChatGPT","Codex" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        $pkgSid = Get-AppContainerSid $pkgFamily
    }

    # OpenAI.Codex uses Desktop Bridge (Windows.FullTrustApplication), so processes run as Win32
    # outside AppContainer SID. Block all package EXEs on physical adapters via -Program too.
    $pkgExes = @()
    if ($pkgLoc -and (Test-Path $pkgLoc)) {
        $pkgExes = @(Get-ChildItem $pkgLoc -Filter "*.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName -Unique)
    }

    $refreshDir = "C:\Tools"
    New-Item -ItemType Directory -Force $refreshDir | Out-Null
    $refreshScript = Join-Path $refreshDir "refresh-chatgpt-killswitch.ps1"
    $refreshCode = @'
$ErrorActionPreference = "SilentlyContinue"
$pkg = Get-AppxPackage -AllUsers | Where-Object { $_.Name -match "OpenAI\.Codex$|ChatGPT" } | Select-Object -First 1
if (-not $pkg) { $pkg = Get-AppxPackage | Where-Object { $_.Name -match "OpenAI\.Codex$|ChatGPT" } | Select-Object -First 1 }
if (-not $pkg -or -not $pkg.InstallLocation) { exit 0 }
$marker = "C:\Tools\.chatgpt_killswitch_loc"
$prev = if (Test-Path $marker) { Get-Content $marker -Raw } else { "" }
if ($prev.Trim() -eq $pkg.InstallLocation.Trim()) { exit 0 }
$phys = Get-NetAdapter | Where-Object { $_.Status -eq "Up" -and $_.InterfaceDescription -notmatch "Wintun|sing|tun|WireGuard|TAP|VPN|Virtual|Hyper-V|Loopback|Meta|Happ" } | Select-Object -ExpandProperty Name
if (-not $phys) { exit 0 }
Get-NetFirewallRule -DisplayName "KillSwitch_ChatGPT_Exe*" | Remove-NetFirewallRule
$exes = Get-ChildItem $pkg.InstallLocation -Filter "*.exe" -Recurse | Select-Object -ExpandProperty FullName -Unique
foreach ($adapter in $phys) {
    foreach ($exe in $exes) {
        $name = [IO.Path]::GetFileName($exe)
        New-NetFirewallRule -DisplayName "KillSwitch_ChatGPT_Exe ($name - $adapter)" -Direction Outbound -Action Block -Profile Any -Program $exe -InterfaceAlias $adapter | Out-Null
    }
}
$pkg.InstallLocation | Set-Content $marker -Force
'@
    Set-Content -Path $refreshScript -Value $refreshCode -Encoding Ascii -Force
    schtasks.exe /Create /TN "KillSwitch_ChatGPT_Refresh" /TR "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$refreshScript`"" /SC ONLOGON /RL HIGHEST /F | Out-Null

    foreach ($adapter in $physAdapters) {
        if ($pkgSid) {
            $rule = New-NetFirewallRule -DisplayName "KillSwitch_ChatGPT ($adapter)" `
                -Direction Outbound -Action Block -Profile Any `
                -Package $pkgSid `
                -InterfaceAlias $adapter
            $flt = $rule | Get-NetFirewallApplicationFilter
            if ([string]::IsNullOrWhiteSpace($flt.Package)) {
                Remove-NetFirewallRule -InputObject $rule -ErrorAction SilentlyContinue
            }
        }
        $exeCount = 0
        foreach ($exe in $pkgExes) {
            $exeName = [IO.Path]::GetFileName($exe)
            New-NetFirewallRule -DisplayName "KillSwitch_ChatGPT_Exe ($exeName - $adapter)" `
                -Direction Outbound -Action Block -Profile Any `
                -Program $exe `
                -InterfaceAlias $adapter | Out-Null
            $exeCount++
        }
        Write-Host "Kill Switch active on ${adapter}: blocked $exeCount package Win32 exes (+ SID + logon auto-refresh)" -ForegroundColor Green
    }
    $pkgLoc | Set-Content "C:\Tools\.chatgpt_killswitch_loc" -Force -ErrorAction SilentlyContinue
} else {
    Write-Host "[WARN] ChatGPT AppxPackage not detected; Kill Switch firewall rule skipped." -ForegroundColor Yellow
}

Write-Host "`n=== [6/6] Creating isolated AI-Browser (VPN) shortcut ===" -ForegroundColor Cyan
if (-not $SkipBrowserShortcut) {
    $browserExe = @(
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        "$env:LOCALAPPDATA\Yandex\YandexBrowser\Application\browser.exe",
        "C:\Program Files\BraveSoftware\Brave-Browser\Application\brave.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1

    if ($browserExe) {
        $profileDir = Join-Path $env:LOCALAPPDATA "AI-Browser"
        New-Item -ItemType Directory -Force $profileDir | Out-Null
        $desktop = [Environment]::GetFolderPath("Desktop")
        $lnkPath = Join-Path $desktop "AI-Browser (VPN).lnk"
        $ws = New-Object -ComObject WScript.Shell
        $sc = $ws.CreateShortcut($lnkPath)
        $sc.TargetPath = $browserExe

        $proxyPort = $null
        if (Test-NetConnection 127.0.0.1 -Port 10808 -InformationLevel Quiet -WarningAction SilentlyContinue) {
            $proxyPort = "socks5://127.0.0.1:10808"
        } elseif (Test-NetConnection 127.0.0.1 -Port 10809 -InformationLevel Quiet -WarningAction SilentlyContinue) {
            $proxyPort = "http://127.0.0.1:10809"
        } else {
            $proxyPort = "socks5://127.0.0.1:10808"
            Write-Host "[WARN] Happ local port 10808/10809 not active yet; shortcut created for socks5://127.0.0.1:10808 (requires Happ connected)." -ForegroundColor Yellow
        }

        $sc.Arguments  = "--user-data-dir=`"$profileDir`" --proxy-server=`"$proxyPort`" --proxy-bypass-list=`"localhost;127.0.0.1`" --host-resolver-rules=`"MAP * ~NOTFOUND , EXCLUDE 127.0.0.1 , EXCLUDE localhost`" --no-first-run `"https://chatgpt.com`""
        $sc.IconLocation = "$browserExe,0"
        $sc.Save()
        Write-Host "Created Desktop shortcut: $lnkPath ($proxyPort)" -ForegroundColor Green
    } else {
        Write-Host "[WARN] No Chromium browser (Chrome/Edge/Yandex/Brave) found for AI-Browser shortcut." -ForegroundColor Yellow
    }
}

Write-Host "`n==================== DONE ====================" -ForegroundColor Green
Write-Host "Happ        : Sing-box TUN + Per-App ONLY (ChatGPT.exe, Codex.exe, codex.exe)"
Write-Host "KillSwitch  : Active on $($physAdapters -join ', ')"
Write-Host "AI-Browser  : Desktop shortcut 'AI-Browser (VPN)'"
Write-Host ""
Write-Host "FINAL CHECK:" -ForegroundColor Yellow
Write-Host "  1) Make sure Happ is connected to 'Germany | AI' or 'USA | AI' (NOT Auto!)"
Write-Host "  2) Verify ChatGPT Desktop works and regular browser keeps local RF IP"
Write-Host "  3) Disconnect Happ briefly and verify ChatGPT cannot connect (Kill Switch test)"
pause
