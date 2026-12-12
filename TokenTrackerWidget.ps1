[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
    Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '"') -WindowStyle Hidden | Out-Null
    exit
}

$script:Root       = $PSScriptRoot
# 优先使用 root.txt 指向的项目目录：改脚本后无需重建 exe，浮窗 / 扩展 / 看板共用同一份 data.json
$script:RootCandidates = New-Object System.Collections.Generic.List[string]
$markerPath = Join-Path $PSScriptRoot 'root.txt'
if (Test-Path -LiteralPath $markerPath) {
    try {
        $markerRoot = (Get-Content -LiteralPath $markerPath -Raw -Encoding UTF8).Trim()
        if ($markerRoot) { $script:RootCandidates.Add($markerRoot) }
    } catch { }
}
$script:RootCandidates.Add($PSScriptRoot)
$script:RootCandidates.Add((Join-Path $env:LOCALAPPDATA 'TokenTracker\app'))
foreach ($candidate in $script:RootCandidates) {
    if ($candidate -and (Test-Path -LiteralPath (Join-Path $candidate 'run.ps1'))) {
        $script:Root = $candidate
        break
    }
}
$script:DataPath   = Join-Path $script:Root 'data.json'
$script:ConfigPath = Join-Path $script:Root 'ui.json'
$script:RunPath    = Join-Path $script:Root 'run.ps1'
$script:OpenPath   = Join-Path $script:Root 'open-dashboard.ps1'
$script:LogDir     = Join-Path $script:Root 'logs'
$script:LogPath    = Join-Path $script:LogDir 'widget.log'
$script:Utf8NoBom  = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path -LiteralPath $script:LogDir)) { New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null }

function Write-WLog {
    param([string]$Message)
    try {
        Add-Content -LiteralPath $script:LogPath -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8
    } catch { }
}

# ---------- 单实例 ----------
$mutex = New-Object System.Threading.Mutex($false, 'Local\TokenTrackerWidget')
if (-not $mutex.WaitOne(0)) { exit }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

# ---------- 配置 ----------
$script:Theme = 'dark'
$script:UiX = $null
$script:UiY = $null
if (Test-Path -LiteralPath $script:ConfigPath) {
    try {
        $raw = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($raw.theme -eq 'light' -or $raw.theme -eq 'dark') { $script:Theme = $raw.theme }
        if ($null -ne $raw.x) { $script:UiX = [double]$raw.x }
        if ($null -ne $raw.y) { $script:UiY = [double]$raw.y }
    } catch { Write-WLog ('读取 ui.json 失败：' + $_.Exception.Message) }
}

function Save-Ui {
    if ($null -eq $script:Win) { return }
    $obj = [ordered]@{
        theme = $script:Theme
        x     = [int][math]::Round($script:Win.Left)
        y     = [int][math]::Round($script:Win.Top)
    }
    try {
        [System.IO.File]::WriteAllText($script:ConfigPath, ($obj | ConvertTo-Json), $script:Utf8NoBom)
    } catch { Write-WLog ('写入 ui.json 失败：' + $_.Exception.Message) }
}

# ---------- 数据 ----------
$script:Today = $null
$script:Meta  = $null

function Read-Data {
    $script:Today = $null
    $script:Meta  = $null
    try {
        $d = Get-Content -LiteralPath $script:DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $script:Meta = $d.meta
        $key = Get-Date -Format 'yyyy-MM-dd'
        $prop = $d.days.PSObject.Properties[$key]
        if ($prop) { $script:Today = $prop.Value }
    } catch { Write-WLog ('读取 data.json 失败：' + $_.Exception.Message) }
}

function Fmt-Num {
    param($n)
    if ($null -eq $n) { return '—' }
    return ([long]$n).ToString('N0')
}
function Fmt-Compact {
    param($n)
    if ($null -eq $n) { return '—' }
    $v = [double]$n
    if ($v -ge 1e9) { return ($v / 1e9).ToString('0.00') + 'B' }
    if ($v -ge 1e6) { return ($v / 1e6).ToString('0.00') + 'M' }
    if ($v -ge 1e3) { return ($v / 1e3).ToString('0.0') + 'K' }
    return ([long]$v).ToString()
}
function Fmt-Usd {
    param($n)
    if ($null -eq $n) { return $null }
    return '$' + ([double]$n).ToString('0.00')
}

# ---------- 界面 ----------
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Token Tracker" Width="48" Height="48" WindowStyle="None"
        AllowsTransparency="True" Background="Transparent" ShowInTaskbar="False"
        Topmost="True" ResizeMode="NoResize" ShowActivated="False" Focusable="False">
  <Border x:Name="Card" Margin="8" Width="32" Height="32" CornerRadius="16" BorderThickness="1.5" Cursor="Arrow">
    <Path x:Name="Icon" Data="M0,12 H3 V7 H0 Z M4.5,12 H7.5 V3.5 H4.5 Z M9,12 H12 V0 H9 Z"
          Width="15" Height="15" Stretch="Uniform" HorizontalAlignment="Center" VerticalAlignment="Center"/>
  </Border>
</Window>
'@

$script:Win = [System.Windows.Markup.XamlReader]::Parse($xaml)
$script:Win.FontFamily = [System.Windows.Media.FontFamily]::new('Microsoft YaHei UI, Segoe UI')

$card  = $script:Win.FindName('Card')
$icon  = $script:Win.FindName('Icon')

$shadow = New-Object System.Windows.Media.Effects.DropShadowEffect
$shadow.BlurRadius = 16
$shadow.ShadowDepth = 2
$shadow.Color = [System.Windows.Media.Colors]::Black
$shadow.Opacity = 0.45
$card.Effect = $shadow

$popup = New-Object System.Windows.Controls.Primitives.Popup
$popup.PlacementTarget = $card
$popup.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Top
$popup.VerticalOffset = -4
$popup.AllowsTransparency = $true
$popup.PopupAnimation = [System.Windows.Controls.Primitives.PopupAnimation]::Fade
$popup.StaysOpen = $true

$popupBorder = New-Object System.Windows.Controls.Border
$popupBorder.CornerRadius = 10
$popupBorder.BorderThickness = 1
$popupBorder.Padding = New-Object System.Windows.Thickness(12, 10, 12, 10)
$popupBorder.IsHitTestVisible = $false

$popupText = New-Object System.Windows.Controls.TextBlock
$popupText.FontSize = 12
$popupText.LineHeight = 20
$popupBorder.Child = $popupText
$popup.Child = $popupBorder

function New-Brush {
    param([string]$Hex)
    $b = New-Object System.Windows.Media.SolidColorBrush
    $b.Color = [System.Windows.Media.ColorConverter]::ConvertFromString($Hex)
    return $b
}

function Apply-Theme {
    if ($script:Theme -eq 'light') {
        $bg = '#FFFFFF'; $bd = '#D0D7DE'; $tx = '#1F2328'; $pp = '#F6F8FA'; $ac = '#8250DF'
        $shadow.Opacity = 0.18
    } else {
        $bg = '#161B22'; $bd = '#30363D'; $tx = '#E6EDF3'; $pp = '#1C2128'; $ac = '#BC8CFF'
        $shadow.Opacity = 0.45
    }
    $script:BorderBrush = New-Brush $bd
    $script:AccentBrush = New-Brush $ac
    $card.Background = New-Brush $bg
    $card.BorderBrush = $script:BorderBrush
    $icon.Fill = New-Brush $ac
    $popupBorder.Background = New-Brush $pp
    $popupBorder.BorderBrush = $script:BorderBrush
    $popupText.Foreground = New-Brush $tx
}

function Update-Popup {
    if ($null -eq $script:Today) {
        $popupText.Text = '今日暂无记录'
        return
    }
    $t = $script:Today
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('今日用量  ' + (Get-Date -Format 'yyyy-MM-dd'))
    if ($null -ne $t.tokens -and [double]$t.tokens -gt 0) { $lines.Add('Token   ' + (Fmt-Num $t.tokens)) }
    $lines.Add('请求    ' + (Fmt-Num $t.requests))
    if ($null -ne $t.cost_usd -and [double]$t.cost_usd -gt 0) { $lines.Add('成本    ' + (Fmt-Usd $t.cost_usd)) }
    if ($null -ne $t.credits -and [double]$t.credits -gt 0) {
        $lines.Add('Trae    ' + ([double]$t.credits).ToString('0.##') + ' 积分 / ¥' + ([double]$t.cost_cny).ToString('0.00'))
    }
    $agents = $t.agents
    if ($agents) {
        foreach ($name in @('Trae', 'Codex', 'Claude', 'dsh')) {
            $a = $agents.$name
            if ($null -eq $a) { continue }
            if ($name -eq 'Trae') {
                if ($null -ne $a.credits) {
                    $lines.Add('· Trae   ' + ([double]$a.credits).ToString('0.##') + ' 积分 / ' + ([long]$a.requests).ToString() + ' 次')
                }
            } else {
                $tok = if ($null -ne $a.tokens) { Fmt-Compact $a.tokens } else { '—' }
                $lines.Add('· ' + $name + '   ' + $tok + ' / ' + ([long]$a.requests).ToString() + ' 次')
            }
        }
    }
    $gen = [string]$script:Meta.generated_at
    if ($gen.Length -ge 16) { $gen = $gen.Substring(11, 5) } else { $gen = Get-Date -Format 'HH:mm' }
    $lines.Add('')
    $lines.Add('数据更新 ' + $gen + ' · 双击打开看板')
    $popupText.Text = ($lines -join "`n")
}

function Update-Widget {
    Read-Data
    Update-Popup
}

# ---------- 打开看板 ----------
function Open-Dashboard {
    try {
        $argLine = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script:OpenPath + '" -Theme ' + $script:Theme
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -WindowStyle Hidden | Out-Null
    } catch { Write-WLog ('打开看板失败：' + $_.Exception.Message) }
}

function Start-DashboardServer {
    # 提前拉起本地看板服务，双击打开时不用再等它初始化
    try {
        $serverPath = Join-Path $script:Root 'dashboard-server.ps1'
        if (-not (Test-Path -LiteralPath $serverPath)) { return }
        $argLine = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $serverPath + '" -Port 17891'
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -WindowStyle Hidden | Out-Null
    } catch { Write-WLog ('预启动看板服务失败：' + $_.Exception.Message) }
}

# ---------- 刷新数据 ----------
$script:Refreshing = $false
$script:ReloadTimer = $null
$script:LastRefreshAt = [DateTime]::MinValue

function Start-Refresh {
    param([switch]$WithTrae05)
    if ($script:Refreshing) { return }
    $script:Refreshing = $true
    $script:LastRefreshAt = Get-Date
    try {
        $argLine = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script:RunPath + '" -Scheduled'
        if ($WithTrae05) { $argLine += ' -RefreshTrae05' }
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -WindowStyle Hidden | Out-Null
    } catch {
        Write-WLog ('启动 run.ps1 失败：' + $_.Exception.Message)
        $script:Refreshing = $false
        return
    }
    $script:ReloadTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:ReloadTimer.Interval = [TimeSpan]::FromSeconds(6)
    $script:ReloadTimer.Add_Tick({
        $script:ReloadTimer.Stop()
        $script:Refreshing = $false
        Update-Widget
        if ($popup.IsOpen) { Update-Popup }
    })
    $script:ReloadTimer.Start()
}

# ---------- 开机启动 ----------
function Get-StartupLnk {
    return (Join-Path ([Environment]::GetFolderPath('Startup')) 'Token Tracker Widget.lnk')
}
function Enable-Startup {
    $vbs = Join-Path $script:Root 'TokenTrackerWidget.vbs'
    $sh = New-Object -ComObject WScript.Shell
    $lnk = $sh.CreateShortcut((Get-StartupLnk))
    $lnk.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
    $lnk.Arguments = '"' + $vbs + '"'
    $lnk.WorkingDirectory = $script:Root
    $lnk.Description = 'Token Tracker 桌面浮窗'
    $lnk.IconLocation = 'shell32.dll,14'
    $lnk.Save()
}
function Disable-Startup {
    $p = Get-StartupLnk
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
}

# ---------- 主题切换 ----------
function Set-Theme {
    param([string]$Name)
    $script:Theme = $Name
    Apply-Theme
    Save-Ui
    if ($popup.IsOpen) { Update-Popup }
}

# ---------- 拖动 / 悬停 / 双击 ----------
$script:DragEnabled = $false
$script:DragMoved = $false
$script:StartMouse = $null
$script:StartLeft = 0.0
$script:StartTop = 0.0
$script:LastClick = [DateTime]::MinValue
$script:DpiScale = 1.0

$script:LongPressTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:LongPressTimer.Interval = [TimeSpan]::FromSeconds(1)
$script:LongPressTimer.Add_Tick({
    $script:LongPressTimer.Stop()
    if ($null -eq $script:StartMouse) { return }
    if ([System.Windows.Input.Mouse]::LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
    $script:DragEnabled = $true
    $script:DragMoved = $false
    $script:StartMouse = [System.Windows.Forms.Cursor]::Position
    $script:StartLeft = $script:Win.Left
    $script:StartTop = $script:Win.Top
    $card.Cursor = [System.Windows.Input.Cursors]::SizeAll
    $card.BorderBrush = $script:AccentBrush
    $popup.IsOpen = $false
})

$card.Add_MouseLeftButtonDown({
    $script:DragEnabled = $false
    $script:DragMoved = $false
    $script:StartMouse = [System.Windows.Forms.Cursor]::Position
    $script:StartLeft = $script:Win.Left
    $script:StartTop = $script:Win.Top
    [void]$card.CaptureMouse()
    $script:LongPressTimer.Stop()
    $script:LongPressTimer.Start()
})

$card.Add_MouseMove({
    if ($null -eq $script:StartMouse) { return }
    if ([System.Windows.Input.Mouse]::LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
    if (-not $script:DragEnabled) { return }
    $p = [System.Windows.Forms.Cursor]::Position
    $s = if ($script:DpiScale -gt 0) { $script:DpiScale } else { 1.0 }
    $dx = ($p.X - $script:StartMouse.X) / $s
    $dy = ($p.Y - $script:StartMouse.Y) / $s
    if (-not $script:DragMoved -and ([math]::Abs($dx) -gt 2 -or [math]::Abs($dy) -gt 2)) { $script:DragMoved = $true }
    if ($script:DragMoved) {
        $script:Win.Left = $script:StartLeft + $dx
        $script:Win.Top = $script:StartTop + $dy
    }
})

$card.Add_MouseLeftButtonUp({
    $script:LongPressTimer.Stop()
    [void]$card.ReleaseMouseCapture()
    $card.Cursor = [System.Windows.Input.Cursors]::Arrow
    $wasLong = $script:DragEnabled
    $wasDrag = ($script:DragEnabled -and $script:DragMoved)
    $script:StartMouse = $null
    $script:DragEnabled = $false
    $script:DragMoved = $false
    $card.BorderBrush = $script:BorderBrush
    if ($wasDrag) { Save-Ui; return }
    if ($wasLong) { return }
    $now = [DateTime]::UtcNow
    if (($now - $script:LastClick).TotalMilliseconds -lt 450) {
        $script:LastClick = [DateTime]::MinValue
        Open-Dashboard
    } else {
        $script:LastClick = $now
    }
})

$card.Add_MouseEnter({
    Update-Popup
    $popup.IsOpen = $true
    if ($null -eq $script:StartMouse) { $card.BorderBrush = $script:AccentBrush }
})

$card.Add_MouseLeave({
    $card.BorderBrush = $script:BorderBrush
    if ($null -ne $script:StartMouse) { return }
    $popup.IsOpen = $false
})

# ---------- 右键菜单 ----------
$menu = New-Object System.Windows.Controls.ContextMenu

$miOpen = New-Object System.Windows.Controls.MenuItem
$miOpen.Header = '打开看板'
$miOpen.Add_Click({ Open-Dashboard })
[void]$menu.Items.Add($miOpen)

$miRefresh = New-Object System.Windows.Controls.MenuItem
$miRefresh.Header = '刷新数据'
$miRefresh.Add_Click({ Start-Refresh })
[void]$menu.Items.Add($miRefresh)

[void]$menu.Items.Add((New-Object System.Windows.Controls.Separator))

$miDark = New-Object System.Windows.Controls.MenuItem
$miDark.Header = '深色主题'
$miDark.IsCheckable = $true
$miDark.Add_Click({ Set-Theme 'dark' })
[void]$menu.Items.Add($miDark)

$miLight = New-Object System.Windows.Controls.MenuItem
$miLight.Header = '浅色主题'
$miLight.IsCheckable = $true
$miLight.Add_Click({ Set-Theme 'light' })
[void]$menu.Items.Add($miLight)

[void]$menu.Items.Add((New-Object System.Windows.Controls.Separator))

$miStartup = New-Object System.Windows.Controls.MenuItem
$miStartup.Header = '开机启动'
$miStartup.IsCheckable = $true
$miStartup.Add_Click({
    if ($miStartup.IsChecked) { Enable-Startup } else { Disable-Startup }
})
[void]$menu.Items.Add($miStartup)

[void]$menu.Items.Add((New-Object System.Windows.Controls.Separator))

$miExit = New-Object System.Windows.Controls.MenuItem
$miExit.Header = '退出'
$miExit.Add_Click({ $script:Win.Close() })
[void]$menu.Items.Add($miExit)

$menu.Add_Opened({
    $miDark.IsChecked = ($script:Theme -eq 'dark')
    $miLight.IsChecked = ($script:Theme -eq 'light')
    $miStartup.IsChecked = (Test-Path -LiteralPath (Get-StartupLnk))
})

$card.ContextMenu = $menu

# ---------- 位置：默认贴任务栏左缘 ----------
$script:Win.Add_Loaded({
    $script:Win.UpdateLayout()
    try {
        $script:DpiScale = [System.Windows.PresentationSource]::FromVisual($card).CompositionTarget.TransformToDevice.M11
    } catch { $script:DpiScale = 1.0 }
    if (-not $script:DpiScale -or $script:DpiScale -le 0) { $script:DpiScale = 1.0 }
    $wa = [System.Windows.SystemParameters]::WorkArea
    $vl = [System.Windows.SystemParameters]::VirtualScreenLeft
    $vt = [System.Windows.SystemParameters]::VirtualScreenTop
    $vr = $vl + [System.Windows.SystemParameters]::VirtualScreenWidth
    $vb = $vt + [System.Windows.SystemParameters]::VirtualScreenHeight
    $w = $script:Win.ActualWidth
    $h = $script:Win.ActualHeight

    # 窗口 48、圆钮 32 + 8 边距：贴左缘仍能完整显示圆钮
    $x = if ($null -ne $script:UiX) { $script:UiX } else { $wa.Left - 6 }
    $y = if ($null -ne $script:UiY) { $script:UiY } else { $wa.Bottom - $h - 6 }
    $x = [math]::Max($wa.Left - 6, [math]::Min($x, $vr - $w))
    $y = [math]::Max($vt, [math]::Min($y, $vb - $h))
    $script:Win.Left = $x
    $script:Win.Top = $y
})

$script:Win.Add_Closed({ Save-Ui })

# ---------- 定时器 ----------
$timerRead = New-Object System.Windows.Threading.DispatcherTimer
$timerRead.Interval = [TimeSpan]::FromSeconds(60)
$timerRead.Add_Tick({ Update-Widget })
$timerRead.Start()

$script:RefreshTick = 0
$timerRefresh = New-Object System.Windows.Threading.DispatcherTimer
$timerRefresh.Interval = [TimeSpan]::FromMinutes(2)
$timerRefresh.Add_Tick({
    $script:RefreshTick++
    # 每 2 分钟兜底增量采集一次；每 5 次（10 分钟）顺带刷新一次 05 积分
    Start-Refresh -WithTrae05:(($script:RefreshTick % 5) -eq 1)
})
$timerRefresh.Start()

# 会话文件有新写入就采集：Codex / Claude 每完成一个请求就会追加日志，
# 这里 15 秒巡检一次，最短 30 秒触发一次采集，避免持续写盘时反复跑
function Get-LatestSessionWrite {
    $latest = [DateTime]::MinValue
    $roots = @(
        (Join-Path $env:USERPROFILE '.codex\sessions'),
        (Join-Path $env:USERPROFILE '.claude\projects')
    )
    foreach ($r in $roots) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        try {
            $f = Get-ChildItem -LiteralPath $r -Recurse -File -Filter '*.jsonl' -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($null -ne $f -and $f.LastWriteTime -gt $latest) { $latest = $f.LastWriteTime }
        } catch { }
    }
    return $latest
}

$script:LastSessionWrite = Get-LatestSessionWrite
$timerWatch = New-Object System.Windows.Threading.DispatcherTimer
$timerWatch.Interval = [TimeSpan]::FromSeconds(15)
$timerWatch.Add_Tick({
    if ($script:Refreshing) { return }
    $w = Get-LatestSessionWrite
    if ($w -le $script:LastSessionWrite) { return }
    $script:LastSessionWrite = $w
    if (((Get-Date) - $script:LastRefreshAt).TotalSeconds -ge 30) { Start-Refresh }
})
$timerWatch.Start()

# ---------- 启动 ----------
Apply-Theme
Update-Widget
Start-DashboardServer

try {
    $age = (Get-Date) - (Get-Item -LiteralPath $script:DataPath).LastWriteTime
    if ($age.TotalMinutes -ge 2) { Start-Refresh -WithTrae05:($age.TotalMinutes -ge 10) }
} catch {
    Start-Refresh -WithTrae05
}

[void]$script:Win.ShowDialog()
