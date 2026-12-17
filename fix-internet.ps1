$ErrorActionPreference = "SilentlyContinue"
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$p  = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit 0
}

Write-Host "=== Resetting VPNs, KillSwitch & DNS ===" -ForegroundColor Cyan
Get-Process | Where-Object { $_.ProcessName -match "^(v2rayN|xray|sing-box|mihomo|incy|incy-worker)$" } | Stop-Process -Force
Get-NetFirewallRule -DisplayName "KillSwitch_ChatGPT*" | Remove-NetFirewallRule
schtasks.exe /Delete /TN "v2rayN_ChatGPT_VPN" /F | Out-Null
Stop-Service -Name "IncyTunnel","AmneziaVPN-service","HappService" -Force
Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -Name ProxyEnable -Value 0
netsh winhttp reset proxy | Out-Null
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ResetServerAddresses
ipconfig /flushdns | Out-Null

Write-Host "`nDONE! Clean direct internet restored." -ForegroundColor Green
Get-DnsClientServerAddress -InterfaceAlias "Ethernet" -AddressFamily IPv4 | Select-Object InterfaceAlias, ServerAddresses
pause
