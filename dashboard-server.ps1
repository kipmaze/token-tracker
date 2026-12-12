# 本地看板服务：为独立看板（Edge 应用窗口）提供页面与“刷新数据”接口
# 仅监听 127.0.0.1，空闲一段时间后自动退出
[CmdletBinding()]
param(
    [int]$Port = 17891,
    [int]$IdleMinutes = 120
)

$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$indexPath = Join-Path $root 'index.html'
$dataPath = Join-Path $root 'data.json'
$pricePath = Join-Path $root 'prices.json'
$runPath = Join-Path $root 'run.ps1'
$logDir = Join-Path $root 'logs'
$logPath = Join-Path $logDir 'server.log'

if (-not (Test-Path -LiteralPath $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}

function Write-SLog {
    param([string]$Message)
    try {
        Add-Content -LiteralPath $logPath -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8
    } catch { }
}

# 同一端口只允许一个实例
$mutex = New-Object System.Threading.Mutex($false, ('Local\TokenTrackerServer_' + $Port))
if (-not $mutex.WaitOne(0)) { exit }

$listener = $null
try {
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()
} catch {
    Write-SLog ('端口 ' + $Port + ' 启动失败：' + $_.Exception.Message)
    exit 1
}

function Send-Bytes {
    param($Stream, [string]$Status, [string]$ContentType, [byte[]]$Body)
    $head = "HTTP/1.1 $Status`r`n" +
            "Content-Type: $ContentType`r`n" +
            "Content-Length: $($Body.Length)`r`n" +
            "Cache-Control: no-store`r`n" +
            "Connection: close`r`n`r`n"
    $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
    $Stream.Write($hb, 0, $hb.Length)
    if ($Body.Length -gt 0) { $Stream.Write($Body, 0, $Body.Length) }
    $Stream.Flush()
}

Write-SLog ('看板服务已启动：127.0.0.1:' + $Port)

$deadline = [DateTime]::UtcNow.AddMinutes($IdleMinutes)
while ($true) {
    if (-not $listener.Pending()) {
        if ([DateTime]::UtcNow -gt $deadline) { break }
        Start-Sleep -Milliseconds 250
        continue
    }

    $client = $listener.AcceptTcpClient()
    try {
        $client.ReceiveTimeout = 5000
        $stream = $client.GetStream()
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII, $false, 1024, $true)
        $requestLine = $reader.ReadLine()
        if ([string]::IsNullOrWhiteSpace($requestLine)) { continue }
        while ($true) {
            $line = $reader.ReadLine()
            if ($null -eq $line -or $line -eq '') { break }
        }

        $parts = $requestLine.Split(' ')
        $path = if ($parts.Length -ge 2) { $parts[1] } else { '/' }
        $deadline = [DateTime]::UtcNow.AddMinutes($IdleMinutes)

        if ($path -match '^/api/refresh') {
            $ok = $true
            $message = ''
            try {
                Write-SLog '开始刷新数据'
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $runPath -RefreshTrae05 | Out-Null
                if ($LASTEXITCODE -ne 0) { throw ('采集脚本退出码 ' + $LASTEXITCODE) }
                Write-SLog '刷新完成'
            } catch {
                $ok = $false
                $message = $_.Exception.Message
                Write-SLog ('刷新失败：' + $message)
            }
            $json = @{ ok = $ok; message = $message; time = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') } | ConvertTo-Json -Compress
            Send-Bytes $stream '200 OK' 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
        } elseif ($path -match '^/api/price') {
            $ok = $true
            $message = ''
            try {
                $query = @{}
                $qi = $path.IndexOf('?')
                if ($qi -ge 0) {
                    foreach ($kv in $path.Substring($qi + 1).Split('&')) {
                        if ([string]::IsNullOrWhiteSpace($kv)) { continue }
                        $pair = $kv.Split('=')
                        $key = [System.Uri]::UnescapeDataString($pair[0])
                        $val = if ($pair.Length -gt 1) { [System.Uri]::UnescapeDataString($pair[1]) } else { '' }
                        $query[$key] = $val
                    }
                }
                $model = [string]$query['model']
                if ([string]::IsNullOrWhiteSpace($model)) { throw '缺少 model 参数' }
                $cfg = $null
                if (Test-Path -LiteralPath $pricePath) {
                    $cfg = [System.IO.File]::ReadAllText($pricePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
                }
                if ($null -eq $cfg) { $cfg = [pscustomobject]@{ models = [pscustomobject]@{} } }
                if ($null -eq $cfg.PSObject.Properties['models']) {
                    $cfg | Add-Member -NotePropertyName 'models' -NotePropertyValue ([pscustomobject]@{}) -Force
                }
                if ($query['remove'] -eq '1') {
                    if ($null -ne $cfg.models.PSObject.Properties[$model]) {
                        $cfg.models.PSObject.Properties.Remove($model)
                    }
                } else {
                    $entry = [pscustomobject]@{
                        inp = [double]$query['inp']
                        out = [double]$query['out']
                        cr  = [double]$query['cr']
                        cc  = [double]$query['cc']
                    }
                    if ($null -ne $cfg.models.PSObject.Properties[$model]) {
                        $cfg.models.PSObject.Properties[$model].Value = $entry
                    } else {
                        $cfg.models | Add-Member -NotePropertyName $model -NotePropertyValue $entry -Force
                    }
                }
                $jsonCfg = $cfg | ConvertTo-Json -Depth 6
                [System.IO.File]::WriteAllText($pricePath, $jsonCfg, (New-Object System.Text.UTF8Encoding($false)))
                Write-SLog ('更新 prices.json：' + $model)
                Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $runPath + '" -Scheduled') -WindowStyle Hidden | Out-Null
            } catch {
                $ok = $false
                $message = $_.Exception.Message
                Write-SLog ('更新价格失败：' + $message)
            }
            $json = @{ ok = $ok; message = $message; time = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') } | ConvertTo-Json -Compress
            Send-Bytes $stream '200 OK' 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
        } elseif ($path -match '^/api/ping') {
            Send-Bytes $stream '200 OK' 'text/plain; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes('ok'))
        } elseif ($path -match '^/api/version') {
            # 只回 data.json 的修改时间戳，前端据此判断是否需要拉新数据
            $ver = ''
            try {
                if (Test-Path -LiteralPath $dataPath) { $ver = [string](Get-Item -LiteralPath $dataPath).LastWriteTimeUtc.Ticks }
            } catch { }
            Send-Bytes $stream '200 OK' 'text/plain; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($ver))
        } elseif ($path -match '^/api/data') {
            if (Test-Path -LiteralPath $dataPath) {
                $bytes = [System.IO.File]::ReadAllBytes($dataPath)
                Send-Bytes $stream '200 OK' 'application/json; charset=utf-8' $bytes
            } else {
                Send-Bytes $stream '404 Not Found' 'text/plain; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes('data.json 不存在'))
            }
        } elseif ($path -match '^/(\?.*)?$' -or $path -match '^/index\.html') {
            if (Test-Path -LiteralPath $indexPath) {
                $bytes = [System.IO.File]::ReadAllBytes($indexPath)
                Send-Bytes $stream '200 OK' 'text/html; charset=utf-8' $bytes
            } else {
                Send-Bytes $stream '404 Not Found' 'text/plain; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes('index.html 不存在'))
            }
        } else {
            Send-Bytes $stream '404 Not Found' 'text/plain; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes('not found'))
        }
    } catch {
        Write-SLog ('请求处理失败：' + $_.Exception.Message)
    } finally {
        try { $client.Close() } catch { }
    }
}

try { $listener.Stop() } catch { }
Write-SLog '看板服务已退出'
