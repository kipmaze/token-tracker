# 内置请求日志：Trae（05 数据）、Codex（本地会话）、Claude（本地转录）
# 只保留近 7 天，不依赖 cc-switch

# 单位：美元 / 100 万 token，inp 输入、out 输出、cr 缓存读、cc 缓存写
# 精确单价写在 models 里；未收录的新模型先按 families 档位、再按 default 估算，界面标“估算”
# 可在项目根目录的 prices.json 里补充/覆盖，改完下次采集自动生效
$script:ModelPrices = @{
    'gpt-6.2-sol'               = @{ inp = 2.00; out = 10.00; cr = 0.10; cc = 2.50 }
    'gpt-6.1-sol'               = @{ inp = 2.00; out = 10.00; cr = 0.10; cc = 2.50 }
    'gpt-6-sol'                 = @{ inp = 2.00; out = 10.00; cr = 0.20; cc = 2.50 }
    'gpt-6.2-astra'             = @{ inp = 8.00; out = 40.00; cr = 0.40; cc = 10.00 }
    'gpt-6.3-astra'             = @{ inp = 8.00; out = 40.00; cr = 0.40; cc = 0.00 }
    'gpt-6-luna'                = @{ inp = 0.10; out = 0.50; cr = 0.01; cc = 0.125 }
    'gpt-6.1-terra'             = @{ inp = 1.00; out = 5.00; cr = 0.05; cc = 1.25 }
    'gpt-6-astra'               = @{ inp = 10.00; out = 50.00; cr = 1.00; cc = 12.50 }
    'gpt-5.6-sol'               = @{ inp = 5.00; out = 30.00; cr = 0.50; cc = 6.25 }
    'gpt-5.6-terra'             = @{ inp = 2.00; out = 12.00; cr = 0.20; cc = 2.50 }
    'gpt-5.5'                   = @{ inp = 5.00; out = 30.00; cr = 0.50; cc = 0.00 }
    'gpt-5.4'                   = @{ inp = 2.50; out = 15.00; cr = 0.25; cc = 0.00 }
    'claude-opus-4-6'           = @{ inp = 5.00; out = 25.00; cr = 0.50; cc = 6.25 }
    'claude-opus-5'             = @{ inp = 5.00; out = 25.00; cr = 0.50; cc = 6.25 }
    'claude-sonnet-5'           = @{ inp = 2.00; out = 10.00; cr = 0.20; cc = 2.50 }
    'claude-sonnet-4-6'         = @{ inp = 3.00; out = 15.00; cr = 0.30; cc = 3.75 }
    'claude-opus-4-5-20251101'  = @{ inp = 5.00; out = 25.00; cr = 0.50; cc = 6.25 }
    'claude-sonnet-4-5-20250929'= @{ inp = 3.00; out = 15.00; cr = 0.30; cc = 3.75 }
    'claude-haiku-4-5-20251001' = @{ inp = 1.00; out = 5.00; cr = 0.10; cc = 1.25 }
    'deepseek-flash'            = @{ inp = 0.30; out = 1.20; cr = 0.006; cc = 0.00 }
    'deepseek-v4-pro'           = @{ inp = 1.32; out = 3.96; cr = 0.044; cc = 0.00 }
    'deepseek-v4.1-flash'       = @{ inp = 0.30; out = 1.20; cr = 0.006; cc = 0.00 }
}

# 未收录模型按名称里的档位词兜底（价格取该档当前在售型号的官方单价）
$script:PriceFamilies = [ordered]@{
    'opus'     = @{ inp = 5.00;  out = 25.00; cr = 0.50;  cc = 6.25 }
    'sonnet'   = @{ inp = 2.00;  out = 10.00; cr = 0.20;  cc = 2.50 }
    'haiku'    = @{ inp = 1.00;  out = 5.00;  cr = 0.10;  cc = 1.25 }
    'astra'    = @{ inp = 8.00;  out = 40.00; cr = 0.40;  cc = 10.00 }
    'terra'    = @{ inp = 1.00;  out = 5.00;  cr = 0.05;  cc = 1.25 }
    'sol'      = @{ inp = 2.00;  out = 10.00; cr = 0.10;  cc = 2.50 }
    'deepseek' = @{ inp = 0.30;  out = 1.20;  cr = 0.006; cc = 0.00 }
}
$script:DefaultPrice = @{ inp = 2.00; out = 10.00; cr = 0.20; cc = 2.50 }
$script:UnpricedModels = @('', '未标注模型')
$script:PriceConfigLoaded = $false
$script:PriceConfigPath = $null

function Get-PriceConfigPath {
    if ($script:PriceConfigPath) { return $script:PriceConfigPath }
    $root = [string]$script:Root
    if ([string]::IsNullOrWhiteSpace($root)) { $root = Split-Path -Parent $PSScriptRoot }
    $script:PriceConfigPath = Join-Path $root 'prices.json'
    return $script:PriceConfigPath
}

function ConvertTo-PriceEntry {
    param($Obj)
    if ($null -eq $Obj) { return $null }
    $e = @{ inp = 0.0; out = 0.0; cr = 0.0; cc = 0.0 }
    foreach ($k in @('inp', 'out', 'cr', 'cc')) {
        if ($null -ne $Obj.PSObject.Properties[$k]) { $e[$k] = [double]$Obj.$k }
    }
    return $e
}

function Initialize-PriceConfig {
    if ($script:PriceConfigLoaded) { return }
    $script:PriceConfigLoaded = $true
    $path = Get-PriceConfigPath
    if (-not (Test-Path -LiteralPath $path)) { return }
    try {
        $cfg = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -ne $cfg.PSObject.Properties['models']) {
            foreach ($p in $cfg.models.PSObject.Properties) {
                $e = ConvertTo-PriceEntry $p.Value
                if ($null -ne $e) { $script:ModelPrices[$p.Name.Trim().ToLowerInvariant()] = $e }
            }
        }
        if ($null -ne $cfg.PSObject.Properties['families']) {
            foreach ($p in $cfg.families.PSObject.Properties) {
                $e = ConvertTo-PriceEntry $p.Value
                if ($null -ne $e) { $script:PriceFamilies[$p.Name.Trim().ToLowerInvariant()] = $e }
            }
        }
        if ($null -ne $cfg.PSObject.Properties['default']) {
            $e = ConvertTo-PriceEntry $cfg.default
            if ($null -ne $e) { $script:DefaultPrice = $e }
        }
    } catch {
        Write-Warning ('prices.json 解析失败，使用内置价格表：' + $_.Exception.Message)
    }
}

function Get-ModelPriceInfo {
    param([string]$Model)
    if ([string]::IsNullOrWhiteSpace($Model)) { return $null }
    $key = $Model.Trim().ToLowerInvariant()
    foreach ($n in $script:UnpricedModels) {
        if ($key -eq $n.ToLowerInvariant()) { return $null }
    }
    Initialize-PriceConfig
    if ($script:ModelPrices.ContainsKey($key)) {
        return @{ price = $script:ModelPrices[$key]; basis = 'exact'; label = $key }
    }
    # 允许 gpt-6.2-sol-high 这类带档位后缀的模型名
    $best = $null
    $bestKey = ''
    foreach ($k in $script:ModelPrices.Keys) {
        if ($key.StartsWith($k) -and $k.Length -gt $bestKey.Length) {
            $best = $script:ModelPrices[$k]
            $bestKey = $k
        }
    }
    if ($null -ne $best) { return @{ price = $best; basis = 'prefix'; label = $bestKey } }
    # 新模型：按名称中的档位词（sonnet / opus / haiku / sol / terra …）估算
    foreach ($t in ($key -split '[-_./\s]+')) {
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        if ($script:PriceFamilies.Contains($t)) {
            return @{ price = $script:PriceFamilies[$t]; basis = 'family'; label = $t }
        }
    }
    return @{ price = $script:DefaultPrice; basis = 'default'; label = '默认档' }
}

function Get-UsageCost {
    param(
        [string]$Model,
        [long]$InputTokens = 0,
        [long]$CachedTokens = 0,
        [long]$OutputTokens = 0,
        [long]$CacheRead = 0,
        [long]$CacheCreation = 0,
        [switch]$InputIncludesCached
    )
    $info = Get-ModelPriceInfo -Model $Model
    if ($null -eq $info) { return $null }
    $p = $info.price
    $inp = $InputTokens
    $cached = 0L
    if ($InputIncludesCached) {
        $cached = $CachedTokens
        $inp = [Math]::Max(0, $InputTokens - $CachedTokens)
    }
    $cost = ($inp / 1e6) * $p.inp +
            ($cached / 1e6) * $p.cr +
            ($CacheRead / 1e6) * $p.cr +
            ($CacheCreation / 1e6) * $p.cc +
            ($OutputTokens / 1e6) * $p.out
    return [ordered]@{
        cost  = [Math]::Round($cost, 6)
        basis = [string]$info.basis
        label = [string]$info.label
    }
}

function ConvertTo-LogTime {
    param([string]$Iso)
    if ([string]::IsNullOrWhiteSpace($Iso)) { return $null }
    try { return [DateTimeOffset]::Parse($Iso).ToLocalTime().DateTime } catch { return $null }
}

function Get-TraeRequestLogs {
    param([string]$DataPath, [datetime]$Cutoff)
    $rows = New-Object System.Collections.ArrayList
    if (-not (Test-Path -LiteralPath $DataPath)) { return $rows }
    $obj = $null
    try { $obj = [System.IO.File]::ReadAllText($DataPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $rows }
    if ($null -eq $obj -or $null -eq $obj.PSObject.Properties['logs']) { return $rows }
    foreach ($l in @($obj.logs)) {
        if ($null -eq $l) { continue }
        $time = [string]$l.time
        if ([string]::IsNullOrWhiteSpace($time)) { continue }
        try {
            if ([datetime]::ParseExact($time, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture) -lt $Cutoff) { continue }
        } catch { continue }
        $tok = $null; $inp = $null; $outp = $null; $crd = $null; $cwr = $null
        if ($null -ne $l.PSObject.Properties['tokens'] -and $null -ne $l.tokens) {
            $tok = [long]$l.tokens
            if ($null -ne $l.PSObject.Properties['input'] -and $null -ne $l.input) { $inp = [long]$l.input }
            if ($null -ne $l.PSObject.Properties['output'] -and $null -ne $l.output) { $outp = [long]$l.output }
            if ($null -ne $l.PSObject.Properties['cache_read'] -and $null -ne $l.cache_read) { $crd = [long]$l.cache_read }
            if ($null -ne $l.PSObject.Properties['cache_creation'] -and $null -ne $l.cache_creation) { $cwr = [long]$l.cache_creation }
        }
        [void]$rows.Add([ordered]@{
            time = $time
            agent = 'Trae'
            model = [string]$l.model
            task = [string]$l.task
            tokens = $tok
            input = $inp
            output = $outp
            cache_read = $crd
            cache_creation = $cwr
            credits = $l.credits
            cost_usd = $null
            cost_cny = $l.cost_cny
            latency_ms = $null
        })
    }
    return $rows
}

function Read-CodexRolloutLines {
    # 从 Codex 会话的 JSONL 文本流中解析 token_usage_record，写入 $Rows（可限定 [Cutoff, Until) 时间窗）
    param(
        [System.IO.TextReader]$Reader,
        [System.Collections.ArrayList]$Rows,
        [datetime]$Cutoff,
        [datetime]$Until = [datetime]::MaxValue
    )
    $turnStart = @{}
    $lastToken = @{}
    $currentModel = ''
    while ($true) {
        $line = $Reader.ReadLine()
        if ($null -eq $line) { break }
        if ($line.IndexOf('"task_started"', [StringComparison]::Ordinal) -lt 0 -and
            $line.IndexOf('"token_usage_record"', [StringComparison]::Ordinal) -lt 0 -and
            $line.IndexOf('"turn_context"', [StringComparison]::Ordinal) -lt 0 -and
            $line.IndexOf('"thread_settings_applied"', [StringComparison]::Ordinal) -lt 0) { continue }
        $o = $null
        try { $o = $line | ConvertFrom-Json } catch { continue }
        if ($o.type -eq 'turn_context' -and $null -ne $o.payload -and -not [string]::IsNullOrWhiteSpace([string]$o.payload.model)) {
            $currentModel = [string]$o.payload.model
            continue
        }
        if ($o.type -eq 'event_msg' -and $null -ne $o.payload -and [string]$o.payload.type -eq 'thread_settings_applied') {
            $tsModel = [string]$o.payload.thread_settings.model
            if (-not [string]::IsNullOrWhiteSpace($tsModel)) { $currentModel = $tsModel }
            continue
        }
        $ts = ConvertTo-LogTime ([string]$o.timestamp)
        if ($null -eq $ts) { continue }
        if ($o.type -eq 'event_msg' -and $null -ne $o.payload -and [string]$o.payload.type -eq 'task_started') {
            $tid = [string]$o.payload.turn_id
            if ($tid) { $turnStart[$tid] = $ts }
            continue
        }
        if ($o.type -ne 'token_usage_record') { continue }
        if ($ts -lt $Cutoff) { continue }
        if ($ts -ge $Until) { continue }
        $tid = [string]$o.payload.turn_id
        $model = [string]$o.payload.model
        if ([string]::IsNullOrWhiteSpace($model)) { $model = $currentModel }
        if ([string]::IsNullOrWhiteSpace($model)) { $model = '未标注模型' }
        $inp = 0L; $cached = 0L; $outp = 0L; $cwrite = 0L; $total = 0L
        $u = $o.payload.usage
        if ($null -ne $u) {
            if ($null -ne $u.input_tokens) { $inp = [long]$u.input_tokens }
            if ($null -ne $u.cached_input_tokens) { $cached = [long]$u.cached_input_tokens }
            if ($null -ne $u.cache_write_input_tokens) { $cwrite = [long]$u.cache_write_input_tokens }
            if ($null -ne $u.output_tokens) { $outp = [long]$u.output_tokens }
            if ($null -ne $u.total_tokens) { $total = [long]$u.total_tokens }
        }
        if ($total -le 0) { $total = $inp + $outp }
        $latency = $null
        if ($tid -and $lastToken.ContainsKey($tid)) {
            $latency = [int][Math]::Round(($ts - $lastToken[$tid]).TotalMilliseconds)
        } elseif ($tid -and $turnStart.ContainsKey($tid)) {
            $latency = [int][Math]::Round(($ts - $turnStart[$tid]).TotalMilliseconds)
        }
        if ($tid) { $lastToken[$tid] = $ts }
        $costInfo = Get-UsageCost -Model $model -InputTokens $inp -CachedTokens $cached -OutputTokens $outp -CacheCreation $cwrite -InputIncludesCached
        [void]$Rows.Add([ordered]@{
            time = $ts.ToString('yyyy-MM-dd HH:mm:ss')
            agent = 'Codex'
            model = $model
            tokens = $total
            input = $inp
            output = $outp
            cache_read = $cached
            cache_creation = $cwrite
            prompt_base = $inp
            credits = $null
            cost_usd = $(if ($null -ne $costInfo) { $costInfo.cost } else { $null })
            cost_basis = $(if ($null -ne $costInfo) { $costInfo.basis } else { 'none' })
            cost_cny = $null
            latency_ms = $latency
        })
    }
}

function Get-CodexRequestLogs {
    param([string]$Root, [datetime]$Cutoff, [hashtable]$Cache, [hashtable]$Next)
    $rows = New-Object System.Collections.ArrayList
    if (-not (Test-Path -LiteralPath $Root)) { return $rows }
    $cutoffKey = $Cutoff.ToString('yyyy-MM-dd HH:mm:ss')
    $files = @(Get-ChildItem -LiteralPath $Root -Recurse -Filter '*.jsonl' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -ge $Cutoff.AddDays(-1) })
    foreach ($f in $files) {
        $cached = $null
        if ($null -ne $Cache -and $Cache.ContainsKey($f.FullName)) { $cached = $Cache[$f.FullName] }
        if ($null -ne $cached -and [long]$cached.len -eq [long]$f.Length -and [long]$cached.mtime -eq [long]$f.LastWriteTimeUtc.Ticks) {
            foreach ($r in @($cached.rows)) {
                if ($null -eq $r -or [string]$r.time -lt $cutoffKey) { continue }
                [void]$rows.Add($r)
            }
            if ($null -ne $Next) { $Next[$f.FullName] = $cached }
            continue
        }
        $fileStart = $rows.Count
        $fs = $null
        try {
            $fs = [System.IO.File]::Open($f.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        } catch { continue }
        try {
            $reader = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
            try {
                Read-CodexRolloutLines -Reader $reader -Rows $rows -Cutoff $Cutoff
            } finally { $reader.Dispose() }
        } finally { $fs.Dispose() }
        if ($null -ne $Next) {
            $fresh = @()
            if ($rows.Count -gt $fileStart) { $fresh = @($rows[$fileStart..($rows.Count - 1)]) }
            $Next[$f.FullName] = @{ len = [long]$f.Length; mtime = [long]$f.LastWriteTimeUtc.Ticks; rows = $fresh }
        }
    }
    return $rows
}

function Get-CodexGapLogs {
    # 补采 cc-switch 缺口的日子（轮转清掉的历史日期、停更后的空档）：从 Codex 本地会话解析
    # Codex 会把旧会话压成 .jsonl.zst，这里用 Node 的 zstd 解压后按同一规则解析，并按文件缓存
    param(
        [string]$Root,
        [datetime[]]$Days,
        [string]$CachePath,
        [datetime]$Cutoff = [datetime]::MinValue,
        [datetime]$Until = [datetime]::MaxValue
    )
    $rows = New-Object System.Collections.ArrayList
    if (-not (Test-Path -LiteralPath $Root)) { return $rows }
    $dayList = @($Days | Where-Object { $null -ne $_ } | Sort-Object)
    if ($dayList.Count -eq 0) { return $rows }
    $cacheFiles = @{}
    if ($CachePath -and (Test-Path -LiteralPath $CachePath)) {
        try {
            $obj = [System.IO.File]::ReadAllText($CachePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ([int]$obj.version -eq 2 -and [string]$obj.prices -eq (Get-PriceSignature)) {
                foreach ($p in $obj.files.PSObject.Properties) {
                    $e = $p.Value
                    $cacheFiles[$p.Name] = @{ len = [long]$e.len; mtime = [long]$e.mtime; rows = @($e.rows) }
                }
            }
        } catch { }
    }
    $next = @{}
    foreach ($k in $cacheFiles.Keys) { $next[$k] = $cacheFiles[$k] }
    $node = $null
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if ($null -ne $nodeCmd) { $node = $nodeCmd.Source }
    $zstScript = 'const z=require(''zlib''),fs=require(''fs'');process.stdout.write(z.zstdDecompressSync(fs.readFileSync(process.env.CODEX_ZST_FILE)));'
    foreach ($day in $dayList) {
        $day = $day.Date
        $dir = Join-Path $Root ($day.ToString('yyyy') + '\' + $day.ToString('MM') + '\' + $day.ToString('dd'))
        if (Test-Path -LiteralPath $dir) {
            $files = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like '*.jsonl' -or $_.Name -like '*.jsonl.zst' })
            foreach ($f in $files) {
                $key = $f.FullName
                $cached = $null
                if ($cacheFiles.ContainsKey($key)) { $cached = $cacheFiles[$key] }
                if ($null -ne $cached -and [long]$cached.len -eq [long]$f.Length -and [long]$cached.mtime -eq [long]$f.LastWriteTimeUtc.Ticks) {
                    foreach ($r in @($cached.rows)) { if ($null -ne $r) { [void]$rows.Add($r) } }
                    $next[$key] = $cached
                    continue
                }
                $fileStart = $rows.Count
                $reader = $null
                $proc = $null
                try {
                    if ($f.Name -like '*.zst') {
                        if (-not $node) { continue }
                        $psi = New-Object System.Diagnostics.ProcessStartInfo
                        $psi.FileName = $node
                        $psi.Arguments = '-e "' + $zstScript + '"'
                        $psi.UseShellExecute = $false
                        $psi.RedirectStandardOutput = $true
                        $psi.RedirectStandardError = $true
                        $psi.CreateNoWindow = $true
                        $psi.EnvironmentVariables['CODEX_ZST_FILE'] = $f.FullName
                        $proc = [System.Diagnostics.Process]::Start($psi)
                        $reader = New-Object System.IO.StreamReader($proc.StandardOutput.BaseStream, [System.Text.Encoding]::UTF8)
                    } else {
                        $fs = [System.IO.File]::Open($f.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                        $reader = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
                    }
                    Read-CodexRolloutLines -Reader $reader -Rows $rows -Cutoff $Cutoff -Until $Until
                } catch { } finally {
                    if ($null -ne $reader) { try { $reader.Dispose() } catch { } }
                    if ($null -ne $proc) {
                        try {
                            if (-not $proc.HasExited) { [void]$proc.WaitForExit(5000) }
                            $proc.Dispose()
                        } catch { }
                    }
                }
                $fresh = @()
                if ($rows.Count -gt $fileStart) { $fresh = @($rows[$fileStart..($rows.Count - 1)]) }
                $next[$key] = @{ len = [long]$f.Length; mtime = [long]$f.LastWriteTimeUtc.Ticks; rows = $fresh }
            }
        }
    }
    if ($CachePath) {
        try {
            $payload = [ordered]@{
                version  = 2
                saved_at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                prices   = Get-PriceSignature
                files    = $next
            }
            $json = $payload | ConvertTo-Json -Depth 8 -Compress
            [System.IO.File]::WriteAllText($CachePath, $json, (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
    }
    return $rows
}

function Get-ClaudeRequestLogs {
    param([string]$Root, [datetime]$Cutoff, [hashtable]$Cache, [hashtable]$Next)
    $rows = New-Object System.Collections.ArrayList
    if (-not (Test-Path -LiteralPath $Root)) { return $rows }
    $cutoffKey = $Cutoff.ToString('yyyy-MM-dd HH:mm:ss')
    $files = @(Get-ChildItem -LiteralPath $Root -Recurse -Filter '*.jsonl' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -ge $Cutoff.AddDays(-1) })
    foreach ($f in $files) {
        $cached = $null
        if ($null -ne $Cache -and $Cache.ContainsKey($f.FullName)) { $cached = $Cache[$f.FullName] }
        if ($null -ne $cached -and [long]$cached.len -eq [long]$f.Length -and [long]$cached.mtime -eq [long]$f.LastWriteTimeUtc.Ticks) {
            foreach ($r in @($cached.rows)) {
                if ($null -eq $r -or [string]$r.time -lt $cutoffKey) { continue }
                [void]$rows.Add($r)
            }
            if ($null -ne $Next) { $Next[$f.FullName] = $cached }
            continue
        }
        $fileStart = $rows.Count
        $lastUser = $null
        $seen = New-Object 'System.Collections.Generic.HashSet[string]'
        $fs = $null
        try {
            $fs = [System.IO.File]::Open($f.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        } catch { continue }
        try {
            $reader = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
            try {
                while ($true) {
                    $line = $reader.ReadLine()
                    if ($null -eq $line) { break }
                    $isUser = $line.IndexOf('"type":"user"', [StringComparison]::Ordinal) -ge 0
                    $isAssistant = $line.IndexOf('"type":"assistant"', [StringComparison]::Ordinal) -ge 0
                    if (-not $isUser -and -not $isAssistant) { continue }
                    $o = $null
                    try { $o = $line | ConvertFrom-Json } catch { continue }
                    $ts = ConvertTo-LogTime ([string]$o.timestamp)
                    if ($null -eq $ts) { continue }
                    if ($isUser -and $o.type -eq 'user') {
                        $lastUser = $ts
                        continue
                    }
                    if ($o.type -ne 'assistant') { continue }
                    $msg = $o.message
                    if ($null -eq $msg) { continue }
                    $mid = [string]$msg.id
                    if ([string]::IsNullOrWhiteSpace($mid)) { $mid = [string]$o.uuid }
                    if ($mid -and -not $seen.Add($mid)) { continue }
                    if ($ts -lt $Cutoff) { continue }
                    $u = $msg.usage
                    if ($null -eq $u) { continue }
                    $inp = 0L; $outp = 0L; $cr = 0L; $cc = 0L
                    if ($null -ne $u.input_tokens) { $inp = [long]$u.input_tokens }
                    if ($null -ne $u.output_tokens) { $outp = [long]$u.output_tokens }
                    if ($null -ne $u.cache_read_input_tokens) { $cr = [long]$u.cache_read_input_tokens }
                    if ($null -ne $u.cache_creation_input_tokens) { $cc = [long]$u.cache_creation_input_tokens }
                    $model = [string]$msg.model
                    if ([string]::IsNullOrWhiteSpace($model)) { $model = '未标注模型' }
                    $costInfo = Get-UsageCost -Model $model -InputTokens $inp -OutputTokens $outp -CacheRead $cr -CacheCreation $cc
                    $latency = $null
                    if ($null -ne $lastUser) {
                        $latency = [int][Math]::Round(($ts - $lastUser).TotalMilliseconds)
                    }
                    [void]$rows.Add([ordered]@{
                        time = $ts.ToString('yyyy-MM-dd HH:mm:ss')
                        agent = 'Claude'
                        model = $model
                        tokens = $inp + $outp + $cr + $cc
                        input = $inp
                        output = $outp
                        cache_read = $cr
                        cache_creation = $cc
                        prompt_base = $inp + $cr + $cc
                        credits = $null
                        cost_usd = $(if ($null -ne $costInfo) { $costInfo.cost } else { $null })
                        cost_basis = $(if ($null -ne $costInfo) { $costInfo.basis } else { 'none' })
                        cost_cny = $null
                        latency_ms = $latency
                    })
                }
            } finally { $reader.Dispose() }
        } finally { $fs.Dispose() }
        if ($null -ne $Next) {
            $fresh = @()
            if ($rows.Count -gt $fileStart) { $fresh = @($rows[$fileStart..($rows.Count - 1)]) }
            $Next[$f.FullName] = @{ len = [long]$f.Length; mtime = [long]$f.LastWriteTimeUtc.Ticks; rows = $fresh }
        }
    }
    return $rows
}

# 导出当前生效的价格表，随 data.json 一起给界面用（界面上可据此改价）
function Get-PriceTable {
    Initialize-PriceConfig
    $models = [ordered]@{}
    foreach ($k in ($script:ModelPrices.Keys | Sort-Object)) {
        $p = $script:ModelPrices[$k]
        $models[$k] = [ordered]@{ inp = $p.inp; out = $p.out; cr = $p.cr; cc = $p.cc }
    }
    $families = [ordered]@{}
    foreach ($k in $script:PriceFamilies.Keys) {
        $p = $script:PriceFamilies[$k]
        $families[$k] = [ordered]@{ inp = $p.inp; out = $p.out; cr = $p.cr; cc = $p.cc }
    }
    $d = $script:DefaultPrice
    return [ordered]@{
        models   = $models
        families = $families
        default  = [ordered]@{ inp = $d.inp; out = $d.out; cr = $d.cr; cc = $d.cc }
    }
}

# ---------- 会话文件解析缓存 ----------
# 只重新解析「长度或修改时间变了」的文件，其余直接复用上次结果，采集耗时可从数秒降到一秒内
$script:LogCacheVersion = 2
$script:LogCachePath = $null

# 当前生效价格表的指纹：价格一变，日志缓存里的成本字段就要重算
function Get-PriceSignature {
    Initialize-PriceConfig
    $sb = New-Object System.Text.StringBuilder
    foreach ($k in ($script:ModelPrices.Keys | Sort-Object)) {
        $p = $script:ModelPrices[$k]
        [void]$sb.Append($k + '=' + $p.inp + '/' + $p.out + '/' + $p.cr + '/' + $p.cc + ';')
    }
    foreach ($k in $script:PriceFamilies.Keys) {
        $p = $script:PriceFamilies[$k]
        [void]$sb.Append('f:' + $k + '=' + $p.inp + '/' + $p.out + '/' + $p.cr + '/' + $p.cc + ';')
    }
    $d = $script:DefaultPrice
    [void]$sb.Append('d=' + $d.inp + '/' + $d.out + '/' + $d.cr + '/' + $d.cc)
    return $sb.ToString()
}

function Get-LogCachePath {
    if ($script:LogCachePath) { return $script:LogCachePath }
    $root = [string]$script:Root
    if ([string]::IsNullOrWhiteSpace($root)) { $root = Split-Path -Parent $PSScriptRoot }
    $dir = Join-Path $root 'logs'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $script:LogCachePath = Join-Path $dir 'logcache.json'
    return $script:LogCachePath
}

function Read-LogCache {
    $files = @{}
    $path = Get-LogCachePath
    if (-not (Test-Path -LiteralPath $path)) { return @{ files = $files } }
    try {
        $obj = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ([int]$obj.version -ne $script:LogCacheVersion) { return @{ files = $files } }
        # 价格表变了，缓存的成本字段就作废，必须重新解析
        if ([string]$obj.prices -ne (Get-PriceSignature)) { return @{ files = $files } }
        foreach ($p in $obj.files.PSObject.Properties) {
            $e = $p.Value
            $files[$p.Name] = @{ len = [long]$e.len; mtime = [long]$e.mtime; rows = @($e.rows) }
        }
    } catch { }
    return @{ files = $files }
}

function Save-LogCache {
    param([hashtable]$Files)
    if ($null -eq $Files -or $Files.Count -eq 0) { return }
    $path = Get-LogCachePath
    $payload = [ordered]@{
        version  = $script:LogCacheVersion
        saved_at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        prices   = Get-PriceSignature
        files    = $Files
    }
    try {
        $json = $payload | ConvertTo-Json -Depth 8 -Compress
        [System.IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Get-RequestLogs {
    param(
        [string]$Trae05Data,
        [string]$CodexRoot,
        [string]$ClaudeRoot,
        [int]$Days = 7,
        [int]$Limit = 5000,
        [switch]$NoLimit
    )
    $cutoff = (Get-Date).Date.AddDays(-($Days - 1))
    $all = New-Object System.Collections.ArrayList
    # Trae 明细来自 05 的全量历史日志，不再按近 7 天截断
    try { foreach ($l in @(Get-TraeRequestLogs -DataPath $Trae05Data -Cutoff ([datetime]::MinValue))) { [void]$all.Add($l) } } catch { }
    $cache = Read-LogCache
    $next = @{}
    try { foreach ($l in @(Get-CodexRequestLogs -Root $CodexRoot -Cutoff $cutoff -Cache $cache.files -Next $next)) { [void]$all.Add($l) } } catch { }
    try { foreach ($l in @(Get-ClaudeRequestLogs -Root $ClaudeRoot -Cutoff $cutoff -Cache $cache.files -Next $next)) { [void]$all.Add($l) } } catch { }
    Save-LogCache -Files $next
    $sorted = @($all | Sort-Object { $_.time } -Descending)
    if (-not $NoLimit -and $sorted.Count -gt $Limit) { $sorted = @($sorted[0..($Limit - 1)]) }
    return ,$sorted
}
