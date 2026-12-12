[CmdletBinding()]
param(
    [switch]$Startup
)

$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$vbs = Join-Path $root 'TokenTrackerWidget.vbs'
$exe = Join-Path $root '00\TokenTracker.exe'
if (-not (Test-Path -LiteralPath $exe) -and -not (Test-Path -LiteralPath $vbs)) {
    throw "缺少启动文件：$exe"
}

$wscript = Join-Path $env:WINDIR 'System32\wscript.exe'
$sh = New-Object -ComObject WScript.Shell

function New-WidgetShortcut {
    param([string]$Path)
    $lnk = $sh.CreateShortcut($Path)
    if (Test-Path -LiteralPath $exe) {
        $lnk.TargetPath = $exe
        $lnk.Arguments = ''
        $lnk.WorkingDirectory = Split-Path -Parent $exe
        $lnk.IconLocation = $exe + ',0'
    } else {
        $lnk.TargetPath = $wscript
        $lnk.Arguments = '"' + $vbs + '"'
        $lnk.WorkingDirectory = $root
        $lnk.IconLocation = 'shell32.dll,14'
    }
    $lnk.Description = 'Token Tracker 桌面浮窗：悬停看今日用量，双击打开看板'
    $lnk.Save()
}

$desktop = [Environment]::GetFolderPath('Desktop')
$desktopLnk = Join-Path $desktop 'Token Tracker.lnk'
New-WidgetShortcut -Path $desktopLnk
Write-Host "已创建桌面快捷方式：$desktopLnk"

if ($Startup) {
    $startupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Token Tracker Widget.lnk'
    New-WidgetShortcut -Path $startupLnk
    Write-Host "已设置开机启动：$startupLnk"
}

Write-Host '双击桌面上的 Token Tracker 即可启动浮窗。'
