[CmdletBinding()]
param(
    [ValidateSet('dark', 'light')]
    [string]$Theme
)

$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$indexPath = Join-Path $root 'index.html'
$runPath = Join-Path $root 'run.ps1'
$serverPath = Join-Path $root 'dashboard-server.ps1'

if (-not $Theme) {
    $Theme = 'dark'
    $cfgPath = Join-Path $root 'ui.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $t = (Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json).theme
            if ($t -eq 'light') { $Theme = 'light' }
        } catch { }
    }
}

if (-not (Test-Path -LiteralPath $indexPath)) {
    if (Test-Path -LiteralPath $runPath) {
        try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $runPath -Scheduled | Out-Null } catch { }
    }
}

function Test-DashboardServer {
    param([int]$Port)
    try {
        $resp = Invoke-WebRequest -Uri ('http://127.0.0.1:' + $Port + '/api/ping') -UseBasicParsing -TimeoutSec 1
        return ($resp.StatusCode -eq 200)
    } catch {
        return $false
    }
}

# 优先使用本地看板服务（支持页面内“刷新数据”按钮）
$port = 0
if (Test-Path -LiteralPath $serverPath) {
    $basePort = 17891
    for ($p = $basePort; $p -le $basePort + 4; $p++) {
        if (Test-DashboardServer -Port $p) {
            $port = $p
            break
        }
    }
    if ($port -eq 0) {
        for ($p = $basePort; $p -le $basePort + 4; $p++) {
            try {
                $argLine = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $serverPath + '" -Port ' + $p
                Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -WindowStyle Hidden | Out-Null
                $deadline = (Get-Date).AddSeconds(2.5)
                while ((Get-Date) -lt $deadline) {
                    Start-Sleep -Milliseconds 200
                    if (Test-DashboardServer -Port $p) { $port = $p; break }
                }
            } catch { }
            if ($port -ne 0) { break }
        }
    }
}

if ($port -ne 0) {
    $url = 'http://127.0.0.1:' + $port + '/?theme=' + $Theme
} else {
    # 服务启动失败时回退到本地文件
    $p = $indexPath.Replace('\', '/')
    $p = $p.Replace('%', '%25').Replace(' ', '%20').Replace('#', '%23')
    $url = 'file:///' + $p + '?theme=' + $Theme
}

$edge = $null
$candidates = @()
if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe') }
if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe') }
if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\Application\msedge.exe') }
foreach ($c in $candidates) {
    if ($c -and (Test-Path -LiteralPath $c)) { $edge = $c; break }
}

if ($edge) {
    Start-Process -FilePath $edge -ArgumentList @("--app=$url", '--window-size=1280,900')
} else {
    Start-Process $url
}
