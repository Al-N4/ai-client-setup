$ErrorActionPreference = "SilentlyContinue"
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$p  = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit 0
}

Write-Host "=== Resetting VPNs, KillSwitch & DNS ===" -ForegroundColor Cyan
Get-Process | Where-Object { $_.ProcessName -match "^(v2rayN|xray|sing-box|mihomo|incy|incy-worker|Happ)$" } | Stop-Process -Force
Get-NetFirewallRule -DisplayName "KillSwitch_ChatGPT*" | Remove-NetFirewallRule
schtasks.exe /Delete /TN "v2rayN_ChatGPT_VPN" /F | Out-Null
Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "Happ"
Stop-Service -Name "IncyTunnel","AmneziaVPN-service","HappService" -Force
Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -Name ProxyEnable -Value 0
netsh winhttp reset proxy | Out-Null

$physAdapters = Get-NetAdapter | Where-Object {
    $_.Status -eq "Up" -and
    $_.InterfaceDescription -notmatch "Wintun|sing|tun|WireGuard|TAP|VPN|Virtual|Hyper-V|Loopback|Meta|Happ"
} | Select-Object -ExpandProperty Name

foreach ($adapter in $physAdapters) {
    Set-DnsClientServerAddress -InterfaceAlias $adapter -ResetServerAddresses
}
ipconfig /flushdns | Out-Null

Write-Host "`nDONE! Clean direct internet restored." -ForegroundColor Green
Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object { $_.InterfaceAlias -in $physAdapters } | Select-Object InterfaceAlias, ServerAddresses
pause
