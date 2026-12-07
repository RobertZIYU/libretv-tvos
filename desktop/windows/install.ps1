# Installs LibreTV for the current user (no admin): copies it to %LOCALAPPDATA%\Programs\LibreTV,
# adds desktop and Start Menu shortcuts, and registers an uninstaller under Settings > Apps.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms

$src = Split-Path -Parent $PSScriptRoot
$dest = Join-Path $env:LOCALAPPDATA 'Programs\LibreTV'
$version = '__VERSION__'
$profileDir = Join-Path $env:LOCALAPPDATA 'LibreTV\browser'

# The server, and the app window (an Edge/Chrome window using LibreTV's own profile).
function Stop-LibreTV {
    Get-Process node -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($dest, [StringComparison]::OrdinalIgnoreCase) } |
        Stop-Process -Force
    Get-CimInstance Win32_Process -Filter "Name='msedge.exe' OR Name='chrome.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($profileDir) } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 500
}

try {
    if (-not $src.Equals($dest, [StringComparison]::OrdinalIgnoreCase)) {
        Write-Host '正在安装 LibreTV……'
        Stop-LibreTV
        if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        Copy-Item -Path (Join-Path $src '*') -Destination $dest -Recurse -Force
    }

    $shell = New-Object -ComObject WScript.Shell
    foreach ($dir in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))) {
        $link = $shell.CreateShortcut((Join-Path $dir 'LibreTV.lnk'))
        $link.TargetPath = Join-Path $dest 'START.bat'
        $link.WorkingDirectory = $dest
        $link.IconLocation = (Join-Path $dest 'LibreTV.ico') + ',0'
        $link.WindowStyle = 7  # minimized: the console only flashes before LibreTV's own window opens
        $link.Description = 'LibreTV 影视搜索'
        $link.Save()
    }

    $sizeKB = [int]((Get-ChildItem $dest -Recurse -File | Measure-Object Length -Sum).Sum / 1KB)
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\LibreTV'
    New-Item -Path $key -Force | Out-Null
    $uninstaller = Join-Path $dest 'tools\uninstall.ps1'
    $values = @{
        DisplayName     = 'LibreTV'
        DisplayVersion  = $version
        Publisher       = 'LibreTV'
        DisplayIcon     = Join-Path $dest 'LibreTV.ico'
        InstallLocation = $dest
        UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$uninstaller`""
    }
    foreach ($name in $values.Keys) { Set-ItemProperty -Path $key -Name $name -Value $values[$name] }
    foreach ($name in 'NoModify', 'NoRepair') { New-ItemProperty -Path $key -Name $name -Value 1 -PropertyType DWord -Force | Out-Null }
    New-ItemProperty -Path $key -Name 'EstimatedSize' -Value $sizeKB -PropertyType DWord -Force | Out-Null

    $answer = [System.Windows.Forms.MessageBox]::Show(
        "安装完成！`n`n桌面和开始菜单里都有 LibreTV 图标了，以后双击图标就能看。`n刚才解压出来的文件夹可以删掉。`n`n现在打开 LibreTV 吗？",
        'LibreTV', 'YesNo', 'Information')
    if ($answer -eq 'Yes') {
        Start-Process -FilePath (Join-Path $dest 'START.bat') -WorkingDirectory $dest -WindowStyle Minimized
    }
}
catch {
    [System.Windows.Forms.MessageBox]::Show("安装失败：$($_.Exception.Message)", 'LibreTV', 'OK', 'Error') | Out-Null
    exit 1
}
