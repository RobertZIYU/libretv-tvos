# Removes LibreTV, its shortcuts and its Settings > Apps entry. Watch history (%LOCALAPPDATA%\LibreTV) is kept.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms

$dest = Join-Path $env:LOCALAPPDATA 'Programs\LibreTV'
$profileDir = Join-Path $env:LOCALAPPDATA 'LibreTV\browser'

# Run from a temp copy so the install folder (which holds this script) can be deleted.
if ($PSCommandPath.StartsWith($dest, [StringComparison]::OrdinalIgnoreCase)) {
    $temp = Join-Path $env:TEMP 'libretv-uninstall.ps1'
    Copy-Item $PSCommandPath $temp -Force
    Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$temp`"")
    exit
}

$answer = [System.Windows.Forms.MessageBox]::Show("确定要卸载 LibreTV 吗？`n`n观看记录和收藏会保留，重新安装后还在。", 'LibreTV', 'YesNo', 'Question')
if ($answer -ne 'Yes') { exit }

try {
    Set-Location $env:TEMP
    Get-Process node -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($dest, [StringComparison]::OrdinalIgnoreCase) } |
        Stop-Process -Force
    Get-CimInstance Win32_Process -Filter "Name='msedge.exe' OR Name='chrome.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($profileDir) } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 500
    foreach ($dir in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))) {
        Remove-Item (Join-Path $dir 'LibreTV.lnk') -ErrorAction SilentlyContinue
    }
    Remove-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\LibreTV' -Recurse -ErrorAction SilentlyContinue
    if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
    [System.Windows.Forms.MessageBox]::Show('LibreTV 已卸载。', 'LibreTV', 'OK', 'Information') | Out-Null
}
catch {
    [System.Windows.Forms.MessageBox]::Show("卸载没有完成：$($_.Exception.Message)", 'LibreTV', 'OK', 'Error') | Out-Null
    exit 1
}
