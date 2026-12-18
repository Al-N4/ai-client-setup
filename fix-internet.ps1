$ErrorActionPreference = "SilentlyContinue"
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$p  = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit 0
}

Write-Host "=== Resetting VPNs, Firewall rules & Proxy ===" -ForegroundColor Cyan
Get-Process | Where-Object { $_.ProcessName -match "^(v2rayN|xray|sing-box|mihomo|incy|incy-worker|Happ)$" } | Stop-Process -Force
Get-NetFirewallRule -DisplayName "KillSwitch_ChatGPT*" | Remove-NetFirewallRule
Get-NetFirewallRule -DisplayName "KillSwitch_Test_NoAlias" | Remove-NetFirewallRule
Unregister-ScheduledTask -TaskName "v2rayN_ChatGPT_VPN" -Confirm:$false
Unregister-ScheduledTask -TaskName "KillSwitch_ChatGPT_Refresh" -Confirm:$false
Remove-Item "C:\Tools\refresh-chatgpt-killswitch.ps1","C:\Tools\.chatgpt_killswitch_loc" -Force
Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "Happ"
Stop-Service -Name "IncyTunnel","AmneziaVPN-service","HappService" -Force
Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -Name ProxyEnable -Value 0
netsh winhttp reset proxy | Out-Null
ipconfig /flushdns | Out-Null

Write-Host "`nDONE! VPNs stopped, test firewall rules removed, proxy reset (adapter DNS left untouched)." -ForegroundColor Green
pause
