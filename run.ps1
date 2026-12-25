[CmdletBinding()]
param(
    [switch]$FullRebuild,
    [switch]$Scheduled,
    [switch]$RefreshTrae05,
    [string]$Trae05Data
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$script:Root = $PSScriptRoot
$script:DataPath = Join-Path $script:Root 'data.json'
$script:HtmlPath = Join-Path $script:Root 'index.html'
$script:TplPath = Join-Path $script:Root 'template.html'
$script:LogDir = Join-Path $script:Root 'logs'
$script:LogPath = Join-Path $script:LogDir 'run.log'
$script:Cst = [TimeSpan]::FromHours(8)
$script:Inv = [System.Globalization.CultureInfo]::InvariantCulture
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:StartDate = '2026-09-05'
$script:CcSwitchDb = Join-Path $env:USERPROFILE '.cc-switch\cc-switch.db'
$script:CodexStateDb = Join-Path $env:USERPROFILE '.codex\state_5.sqlite'
$script:CodexSessions = Join-Path $env:USERPROFILE '.codex\sessions'
$script:CodexGapCache = Join-Path $script:LogDir 'codex_gap_cache.json'
$script:ClaudeProjects = Join-Path $env:USERPROFILE '.claude\projects'
$script:Trae05Data = if ($Trae05Data) { $Trae05Data } else { Join-Path (Split-Path -Parent $script:Root) '05#points tracker\data.json' }
if (-not (Test-Path -LiteralPath $script:Trae05Data) -and $env:TOKEN_TRACKER_TRAE05) {
    $script:Trae05Data = $env:TOKEN_TRACKER_TRAE05
}
$script:PriceConfigPath = Join-Path $script:Root 'prices.json'
$script:AgentOrder = @('Trae', 'Codex', 'Claude', 'dsh')

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 } catch { }
    if (-not $Scheduled) { Write-Host $line }
}

function New-AgentAgg {
    return @{
        tokens = 0L
        input = 0L
        output = 0L
        cache_read = 0L
        cache_creation = 0L
        prompt_base = 0L
        requests = 0
        sessions = 0
        cost_usd = 0.0
        credits = 0.0
        cost_cny = 0.0
        token_requests = 0
        has_tokens = $false
        has_breakdown = $false
        has_prompt_base = $false
        has_cost_usd = $false
        has_credits = $false
        estimated = $false
        cost_estimated = $false
        sources = New-Object 'System.Collections.Generic.HashSet[string]'
        notes = New-Object 'System.Collections.Generic.HashSet[string]'
    }
}

function Add-AgentRow {
    param($Agg, $Row)
    if ($null -ne $Row.tokens) { $Agg.tokens += [long]$Row.tokens; $Agg.has_tokens = $true }
    if ($null -ne $Row.input) { $Agg.input += [long]$Row.input; $Agg.has_breakdown = $true }
    if ($null -ne $Row.output) { $Agg.output += [long]$Row.output; $Agg.has_breakdown = $true }
    if ($null -ne $Row.cache_read) { $Agg.cache_read += [long]$Row.cache_read; $Agg.has_breakdown = $true }
    if ($null -ne $Row.cache_creation) { $Agg.cache_creation += [long]$Row.cache_creation; $Agg.has_breakdown = $true }
    if ($null -ne $Row.prompt_base) { $Agg.prompt_base += [long]$Row.prompt_base; $Agg.has_prompt_base = $true }
    $Agg.requests += [int]$Row.requests
    if ($null -ne $Row.token_requests) { $Agg.token_requests += [int]$Row.token_requests }
    if ($null -ne $Row.sessions) { $Agg.sessions += [int]$Row.sessions }
    if ($null -ne $Row.cost_usd) { $Agg.cost_usd += [double]$Row.cost_usd; $Agg.has_cost_usd = $true }
    if ($null -ne $Row.credits) { $Agg.credits += [double]$Row.credits; $Agg.has_credits = $true }
    if ($null -ne $Row.cost_cny) { $Agg.cost_cny += [double]$Row.cost_cny; $Agg.has_credits = $true }
    if ($Row.estimated) { $Agg.estimated = $true }
    if ($Row.cost_estimated) { $Agg.cost_estimated = $true }
    if (-not [string]::IsNullOrWhiteSpace([string]$Row.source)) { [void]$Agg.sources.Add([string]$Row.source) }
    if (-not [string]::IsNullOrWhiteSpace([string]$Row.note)) { [void]$Agg.notes.Add([string]$Row.note) }
}

function Build-Data {
    param(
        [System.Collections.ArrayList]$Rows,
        [string]$GeneratedAt,
        $LastSuccess,
        $LastError,
        [string]$LastAttempt,
        $Logs,
        $PriceNotes
    )

    $days = @{}
    foreach ($r in $Rows) {
        if ($null -eq $r) { continue }
        $date = [string]$r.date
        if ([string]::IsNullOrWhiteSpace($date)) { continue }
        if ($date -lt $script:StartDate) { continue }
        if (-not $days.ContainsKey($date)) {
            $days[$date] = @{
                agents = @{}
                modelMap = @{}
            }
        }
        $d = $days[$date]
        $agent = [string]$r.agent
        if (-not $d.agents.ContainsKey($agent)) { $d.agents[$agent] = New-AgentAgg }
        Add-AgentRow -Agg $d.agents[$agent] -Row $r

        $mk = $agent + '|' + [string]$r.model
        if (-not $d.modelMap.ContainsKey($mk)) {
            $ma = New-AgentAgg
            $ma['agent'] = $agent
            $ma['model'] = [string]$r.model
            $d.modelMap[$mk] = $ma
        }
        Add-AgentRow -Agg $d.modelMap[$mk] -Row $r
    }

    $totalTokens = 0L
    $totalRequests = 0
    $totalCostUsd = 0.0
    $totalCredits = 0.0
    $totalCostCny = 0.0
    $totalCacheRead = 0L
    $totalCachePrompt = 0L
    $activeDays = 0
    $maxDay = $null
    $perAgent = @{}
    foreach ($name in $script:AgentOrder) {
        $perAgent[$name] = @{
            tokens = 0L; requests = 0; cost_usd = 0.0; credits = 0.0; cost_cny = 0.0; days = 0
            has_tokens = $false; has_credits = $false
        }
    }

    $orderedDays = [ordered]@{}
    foreach ($date in ($days.Keys | Sort-Object)) {
        $d = $days[$date]
        $dayTokens = 0L
        $dayRequests = 0
        $dayCostUsd = 0.0
        $dayCredits = 0.0
        $dayCostCny = 0.0
        $dayCacheRead = 0L
        $dayCachePrompt = 0L

        $agentsOut = [ordered]@{}
        $rawNames = @($d.agents.Keys | Sort-Object)
        $agentNames = @($script:AgentOrder | Where-Object { $rawNames -contains $_ }) + @($rawNames | Where-Object { $script:AgentOrder -notcontains $_ })

        foreach ($agentName in $agentNames) {
            $a = $d.agents[$agentName]
            $agentsOut[$agentName] = [ordered]@{
                tokens = $(if ($a.has_tokens) { $a.tokens } else { $null })
                input = $(if ($a.has_breakdown) { $a.input } else { $null })
                output = $(if ($a.has_breakdown) { $a.output } else { $null })
                cache_read = $(if ($a.has_breakdown) { $a.cache_read } else { $null })
                cache_creation = $(if ($a.has_breakdown) { $a.cache_creation } else { $null })
                prompt_base = $(if ($a.has_prompt_base) { $a.prompt_base } else { $null })
                requests = $a.requests
                sessions = $a.sessions
                cost_usd = $(if ($a.has_cost_usd) { [Math]::Round($a.cost_usd, 6) } else { $null })
                credits = $(if ($a.has_credits) { [Math]::Round($a.credits, 4) } else { $null })
                cost_cny = $(if ($a.has_credits) { [Math]::Round($a.cost_cny, 4) } else { $null })
                estimated = $a.estimated
                cost_estimated = $a.cost_estimated
                sources = @($a.sources)
                notes = @($a.notes)
            }
            if ($a.has_tokens) { $dayTokens += $a.tokens }
            if ($a.has_prompt_base) { $dayCachePrompt += $a.prompt_base; $dayCacheRead += $a.cache_read }
            $dayRequests += $a.requests
            if ($a.has_cost_usd) { $dayCostUsd += $a.cost_usd }
            if ($a.has_credits) { $dayCredits += $a.credits; $dayCostCny += $a.cost_cny }

            if (-not $perAgent.ContainsKey($agentName)) {
                $perAgent[$agentName] = @{ tokens = 0L; requests = 0; cost_usd = 0.0; credits = 0.0; cost_cny = 0.0; days = 0; has_tokens = $false; has_credits = $false }
            }
            if ($a.has_tokens) { $perAgent[$agentName].tokens += $a.tokens; $perAgent[$agentName].has_tokens = $true }
            $perAgent[$agentName].requests += $a.requests
            if ($a.has_cost_usd) { $perAgent[$agentName].cost_usd += $a.cost_usd }
            if ($a.has_credits) { $perAgent[$agentName].credits += $a.credits; $perAgent[$agentName].cost_cny += $a.cost_cny; $perAgent[$agentName].has_credits = $true }
            if ($a.has_tokens -or $a.has_credits) { $perAgent[$agentName].days++ }
        }

        $modelsOut = New-Object System.Collections.ArrayList
        foreach ($mk in $d.modelMap.Keys) {
            $m = $d.modelMap[$mk]
            [void]$modelsOut.Add([ordered]@{
                agent = $m.agent
                model = $m.model
                tokens = $(if ($m.has_tokens) { $m.tokens } else { $null })
                cache_read = $(if ($m.has_breakdown) { $m.cache_read } else { $null })
                prompt_base = $(if ($m.has_prompt_base) { $m.prompt_base } else { $null })
                requests = $m.requests
                token_requests = $m.token_requests
                cost_usd = $(if ($m.has_cost_usd) { [Math]::Round($m.cost_usd, 6) } else { $null })
                credits = $(if ($m.has_credits) { [Math]::Round($m.credits, 4) } else { $null })
                cost_cny = $(if ($m.has_credits) { [Math]::Round($m.cost_cny, 4) } else { $null })
                estimated = $m.estimated
                cost_estimated = $m.cost_estimated
                sources = @($m.sources)
            })
        }

        $orderedDays[$date] = [ordered]@{
            tokens = $dayTokens
            requests = $dayRequests
            cost_usd = [Math]::Round($dayCostUsd, 6)
            credits = [Math]::Round($dayCredits, 4)
            cost_cny = [Math]::Round($dayCostCny, 4)
            agents = $agentsOut
            models = @($modelsOut)
        }

        if ($dayTokens -gt 0 -or $dayCredits -gt 0) { $activeDays++ }
        $totalTokens += $dayTokens
        $totalRequests += $dayRequests
        $totalCostUsd += $dayCostUsd
        $totalCredits += $dayCredits
        $totalCostCny += $dayCostCny
        $totalCacheRead += $dayCacheRead
        $totalCachePrompt += $dayCachePrompt
        if ($null -eq $maxDay -or $dayTokens -gt [long]$maxDay.tokens -or ($dayTokens -eq [long]$maxDay.tokens -and $dayCredits -gt [double]$maxDay.credits)) {
            $maxDay = @{ date = $date; tokens = $dayTokens; credits = [Math]::Round($dayCredits, 4) }
        }
    }

    $agentsMeta = [ordered]@{}
    foreach ($name in ($perAgent.Keys | Sort-Object)) {
        $pa = $perAgent[$name]
        $agentsMeta[$name] = [ordered]@{
            tokens = $pa.tokens
            requests = $pa.requests
            cost_usd = [Math]::Round($pa.cost_usd, 4)
            credits = [Math]::Round($pa.credits, 4)
            cost_cny = [Math]::Round($pa.cost_cny, 4)
            days = $pa.days
            has_tokens = $pa.has_tokens
            has_credits = $pa.has_credits
        }
    }

    $notes = New-Object System.Collections.ArrayList
    [void]$notes.Add('Codex 2026-09-05～10-05 仅有线程级累计值，已归到线程创建日，无逐轮明细。')
    [void]$notes.Add('Claude 2026-09-29～10-05 的本地转录已被 Claude Code 清理，仅能显示 0；更早记录无法从本地恢复。')
    [void]$notes.Add('2026-11-07～11-08 两个数据源均无记录，按无使用处理。')
    [void]$notes.Add('Cursor 本地没有 token 用量账本，未纳入统计；Antigravity 未使用。')
    [void]$notes.Add('请求日志与近 7 天汇总优先使用 Trae 官方接口、Codex 本地会话与 Claude 本地转录；本地会话已清理的日期回退到 cc-switch 历史账本。')
    [void]$notes.Add('Codex/Claude 的 token 总量按各自原生口径：Codex 的 cached_input 属于 input 子集，Claude 的 cache_read 单独计入。')
    [void]$notes.Add('Trae 的 Token 明细仅 2026-12-22 19:02 之后的新计费通道消息有；更早记录只有积分/¥，因此 Trae 行 Token 与请求数分别标注覆盖条数；缓存命中率只统计 Codex / Claude。')
    if (-not [string]::IsNullOrWhiteSpace($script:Trae05GeneratedAt)) {
        [void]$notes.Add('Trae 数据来自 05#points tracker 的 data.json（生成于 ' + $script:Trae05GeneratedAt + '）。')
    }
    if ($null -ne $PriceNotes) {
        foreach ($n in @($PriceNotes)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$n)) { [void]$notes.Add([string]$n) }
        }
    }

    $today = ([DateTimeOffset]::UtcNow.ToOffset($script:Cst)).ToString('yyyy-MM-dd')
    $meta = [ordered]@{
        version = 1
        generated_at = $GeneratedAt
        start_date = $script:StartDate
        end_date = $today
        active_days = $activeDays
        total_tokens = $totalTokens
        total_requests = $totalRequests
        total_cost_usd = [Math]::Round($totalCostUsd, 4)
        total_credits = [Math]::Round($totalCredits, 4)
        total_cost_cny = [Math]::Round($totalCostCny, 4)
        cache_read = $totalCacheRead
        cache_prompt = $totalCachePrompt
        max_day = $maxDay
        agent_order = $script:AgentOrder
        agents = $agentsMeta
        notes = @($notes)
        sources = [ordered]@{
            ccswitch = $script:CcSwitchDb
            codex_state = $script:CodexStateDb
            trae05 = $script:Trae05Data
            prices = $script:PriceConfigPath
        }
        prices = Get-PriceTable
        trae_generated_at = $script:Trae05GeneratedAt
        last_success = $LastSuccess
        last_error = $LastError
        last_attempt = $LastAttempt
    }

    return [ordered]@{ meta = $meta; days = $orderedDays; logs = @($Logs) }
}

function Save-Data {
    param($Data)
    $json = $Data | ConvertTo-Json -Depth 12
    $tmp = $script:DataPath + '.tmp'
    try {
        [System.IO.File]::WriteAllText($tmp, $json, $script:Utf8NoBom)
        Move-Item -LiteralPath $tmp -Destination $script:DataPath -Force
    } catch {
        [System.IO.File]::WriteAllText($script:DataPath, $json, $script:Utf8NoBom)
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

function Write-Dashboard {
    param($Data)
    if (-not (Test-Path -LiteralPath $script:TplPath)) { throw "缺少模板文件：$($script:TplPath)" }
    $tpl = [System.IO.File]::ReadAllText($script:TplPath, [System.Text.Encoding]::UTF8)
    $json = $Data | ConvertTo-Json -Depth 12 -Compress
    $json = $json.Replace('<', '\u003c')
    $json = $json.Replace([string][char]0x2028, '\u2028').Replace([string][char]0x2029, '\u2029')
    $html = $tpl.Replace('/*__DATA__*/', $json)
    [System.IO.File]::WriteAllText($script:HtmlPath, $html, $script:Utf8NoBom)
}

# ---------------- 主流程 ----------------
if (-not (Test-Path -LiteralPath $script:LogDir)) {
    New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
}
if (Test-Path -LiteralPath $script:LogPath) {
    try {
        if ((Get-Item -LiteralPath $script:LogPath).Length -gt 2MB) {
            Move-Item -LiteralPath $script:LogPath -Destination (Join-Path $script:LogDir 'run.old.log') -Force
        }
    } catch { }
}

. (Join-Path $script:Root 'providers\sqlite.ps1')
. (Join-Path $script:Root 'providers\ccswitch.ps1')
. (Join-Path $script:Root 'providers\codex_threads.ps1')
. (Join-Path $script:Root 'providers\trae.ps1')
. (Join-Path $script:Root 'providers\request_logs.ps1')

$mutex = New-Object System.Threading.Mutex($false, 'TokenTracker_Collector')
$hasLock = $false
try {
    try { $hasLock = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $hasLock = $true }
    if (-not $hasLock) {
        Write-Log '已有采集实例正在运行，本次退出' 'WARN'
        return
    }

    Write-Log '===== Token Tracker 开始 ====='
    $generatedAt = ([DateTimeOffset]::UtcNow.ToOffset($script:Cst)).ToString('yyyy-MM-dd HH:mm:ss')

    if ($RefreshTrae05) {
        $trae05Run = Join-Path (Split-Path -Parent $script:Trae05Data) 'run.ps1'
        if (Test-Path -LiteralPath $trae05Run) {
            Write-Log '先刷新 05 积分数据'
            try {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $trae05Run -Scheduled | Out-Null
                if ($LASTEXITCODE -ne 0) {
                    Write-Log ('05 采集退出码 ' + $LASTEXITCODE) 'WARN'
                } else {
                    Write-Log '05 积分数据刷新完成'
                }
            } catch {
                Write-Log ('05 积分刷新失败：' + $_.Exception.Message) 'WARN'
            }
        } else {
            Write-Log ('未找到 05 采集脚本：' + $trae05Run) 'WARN'
        }
    }

    $oldData = $null
    if (Test-Path -LiteralPath $script:DataPath) {
        try { $oldData = [System.IO.File]::ReadAllText($script:DataPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { }
    }
    $prevSuccess = $null
    if ($null -ne $oldData -and $null -ne $oldData.PSObject.Properties['meta'] -and $null -ne $oldData.meta.PSObject.Properties['last_success']) {
        $prevSuccess = [string]$oldData.meta.last_success
    }

    $rows = New-Object System.Collections.ArrayList
    $errors = New-Object System.Collections.ArrayList

    $ccRows = @()
    try {
        $ccRows = @(Get-CcSwitchUsage -DbPath $script:CcSwitchDb)
        Write-Log ("cc-switch：{0} 条聚合记录" -f $ccRows.Count)
    } catch {
        $msg = 'cc-switch：' + $_.Exception.Message
        [void]$errors.Add($msg)
        Write-Log $msg 'ERROR'
    }

    $allLogRows = @()
    try {
        $allLogRows = Get-RequestLogs -Trae05Data $script:Trae05Data -CodexRoot $script:CodexSessions -ClaudeRoot $script:ClaudeProjects -NoLimit
        Write-Log ("请求日志：{0} 条（Trae / Codex / Claude，近 7 天）" -f $allLogRows.Count)
    } catch {
        $msg = '请求日志：' + $_.Exception.Message
        [void]$errors.Add($msg)
        Write-Log $msg 'ERROR'
        if ($null -ne $oldData -and $null -ne $oldData.PSObject.Properties['logs']) { $allLogRows = @($oldData.logs) }
    }

    # cc-switch 轮转清掉的历史日期、停更后的空档：从 Codex 本地会话补采（含 .jsonl.zst）
    # 覆盖范围：cc-switch 日聚合（rollup）最后一天之后 ~ 本地近 7 天窗口之前；只采 cc-switch 当前没有 Codex 记录的日子
    try {
        $localStart = (Get-Date).Date.AddDays(-6)
        $ccRollupLast = $null
        $ccCodexDays = @{}
        foreach ($r in $ccRows) {
            $rd = [string]$r.date
            if (-not $rd) { continue }
            if ([string]$r.source -eq 'ccswitch-rollup') {
                if ($null -eq $ccRollupLast -or $rd -gt $ccRollupLast) { $ccRollupLast = $rd }
            } elseif ([string]$r.agent -eq 'Codex') {
                $ccCodexDays[$rd] = $true
            }
        }
        if ($ccRollupLast) {
            $gapStart = [datetime]::ParseExact($ccRollupLast, 'yyyy-MM-dd', $script:Inv).AddDays(1)
            $gapDays = New-Object System.Collections.ArrayList
            $d = $gapStart
            while ($d -lt $localStart) {
                if (-not $ccCodexDays.ContainsKey($d.ToString('yyyy-MM-dd'))) { [void]$gapDays.Add($d) }
                $d = $d.AddDays(1)
            }
            if ($gapDays.Count -gt 0) {
                $gapRows = @(Get-CodexGapLogs -Root $script:CodexSessions -Days @($gapDays) -Cutoff ([datetime]::MinValue) -Until $localStart -CachePath $script:CodexGapCache)
                if ($gapRows.Count -gt 0) {
                    $allLogRows = @($allLogRows) + @($gapRows)
                    Write-Log ("Codex 空档补采（{0} 天，{1} ~ {2} 间缺 cc-switch 的日子）：{3} 条" -f $gapDays.Count, $gapStart.ToString('yyyy-MM-dd'), $localStart.AddDays(-1).ToString('yyyy-MM-dd'), $gapRows.Count)
                }
            }
        }
    } catch {
        $msg = 'Codex 空档补采：' + $_.Exception.Message
        [void]$errors.Add($msg)
        Write-Log $msg 'ERROR'
    }
    # 日志列表：Trae 明细全量保留（来自 05 的全部历史），Codex/Claude 仍取最新 5000 条
    $traeLogRows = @($allLogRows | Where-Object { $null -ne $_ -and [string]$_.agent -eq 'Trae' })
    $otherLogRows = @($allLogRows | Where-Object { $null -ne $_ -and [string]$_.agent -ne 'Trae' } | Select-Object -First 5000)
    $logRows = @(@($traeLogRows + $otherLogRows) | Sort-Object { [string]$_.time } -Descending)

    # 近 7 天 Codex/Claude 汇总优先用本地日志；本地日志少于 cc-switch 的日期仍保留 cc-switch
    $localAgg = @{}
    foreach ($l in $allLogRows) {
        if ($null -eq $l) { continue }
        $agent = [string]$l.agent
        if ($agent -ne 'Codex' -and $agent -ne 'Claude') { continue }
        $time = [string]$l.time
        if ($time.Length -lt 10) { continue }
        $date = $time.Substring(0, 10)
        $mk = $date + '|' + $agent + '|' + [string]$l.model
        if (-not $localAgg.ContainsKey($mk)) {
            $localAgg[$mk] = @{
                date = $date; agent = $agent; model = [string]$l.model
                tokens = 0L; input = 0L; output = 0L; cache_read = 0L; cache_creation = 0L; prompt_base = 0L
                requests = 0; cost_usd = 0.0; has_breakdown = $false; has_cost = $false
            }
        }
        $a = $localAgg[$mk]
        if ($null -ne $l.tokens) { $a.tokens += [long]$l.tokens }
        if ($null -ne $l.input) { $a.input += [long]$l.input; $a.has_breakdown = $true }
        if ($null -ne $l.output) { $a.output += [long]$l.output; $a.has_breakdown = $true }
        if ($null -ne $l.cache_read) { $a.cache_read += [long]$l.cache_read; $a.has_breakdown = $true }
        if ($null -ne $l.cache_creation) { $a.cache_creation += [long]$l.cache_creation; $a.has_breakdown = $true }
        if ($null -ne $l.prompt_base) { $a.prompt_base += [long]$l.prompt_base }
        $a.requests++
        if ($null -ne $l.cost_usd) { $a.cost_usd += [double]$l.cost_usd; $a.has_cost = $true }
        $basis = [string]$l.cost_basis
        if ($basis -eq 'family' -or $basis -eq 'default') { $a.cost_estimated = $true }
    }

    $localRows = New-Object System.Collections.ArrayList
    $localDayAgent = @{}
    foreach ($a in $localAgg.Values) {
        $k = $a.date + '|' + $a.agent
        if (-not $localDayAgent.ContainsKey($k)) { $localDayAgent[$k] = 0L }
        $localDayAgent[$k] += $a.tokens
        [void]$localRows.Add(@{
            date = $a.date
            agent = $a.agent
            model = $a.model
            tokens = $a.tokens
            input = $(if ($a.has_breakdown) { $a.input } else { $null })
            output = $(if ($a.has_breakdown) { $a.output } else { $null })
            cache_read = $(if ($a.has_breakdown) { $a.cache_read } else { $null })
            cache_creation = $(if ($a.has_breakdown) { $a.cache_creation } else { $null })
            prompt_base = $(if ($a.has_breakdown) { $a.prompt_base } else { $null })
            requests = $a.requests
            sessions = 0
            cost_usd = $(if ($a.has_cost) { $a.cost_usd } else { $null })
            credits = $null
            cost_cny = $null
            estimated = $false
            cost_estimated = $a.cost_estimated
            source = 'local-log'
            note = '本地会话'
        })
    }

    $ccDayAgent = @{}
    foreach ($r in $ccRows) {
        if ($r.agent -ne 'Codex' -and $r.agent -ne 'Claude') { continue }
        $k = [string]$r.date + '|' + [string]$r.agent
        if (-not $ccDayAgent.ContainsKey($k)) { $ccDayAgent[$k] = 0L }
        if ($null -ne $r.tokens) { $ccDayAgent[$k] += [long]$r.tokens }
    }

    $useLocal = @{}
    foreach ($k in $localDayAgent.Keys) {
        $ccTokens = 0L
        if ($ccDayAgent.ContainsKey($k)) { $ccTokens = [long]$ccDayAgent[$k] }
        if ([long]$localDayAgent[$k] -ge $ccTokens) { $useLocal[$k] = $true }
    }

    foreach ($r in $ccRows) {
        if ($r.agent -eq 'Codex' -or $r.agent -eq 'Claude') {
            $k = [string]$r.date + '|' + [string]$r.agent
            if ($useLocal.ContainsKey($k)) { continue }
        }
        [void]$rows.Add($r)
    }
    foreach ($r in $localRows) {
        $k = $r.date + '|' + $r.agent
        if ($useLocal.ContainsKey($k)) { [void]$rows.Add($r) }
    }
    $localDays = @($useLocal.Keys | ForEach-Object { ($_ -split '\|')[0] } | Sort-Object -Unique).Count
    Write-Log ("本地日志接管：{0} 个日期（近 7 天汇总优先本地，缺失日期回退 cc-switch）" -f $localDays)

    try {
        $cxRows = @(Get-CodexThreadUsage -DbPath $script:CodexStateDb)
        foreach ($r in $cxRows) { [void]$rows.Add($r) }
        Write-Log ("Codex 线程库：{0} 条记录" -f $cxRows.Count)
    } catch {
        $msg = 'Codex 线程库：' + $_.Exception.Message
        [void]$errors.Add($msg)
        Write-Log $msg 'ERROR'
    }

    try {
        $traeRows = @(Get-TraeUsage -DataPath $script:Trae05Data)
        foreach ($r in $traeRows) { [void]$rows.Add($r) }
        Write-Log ("Trae：{0} 条记录" -f $traeRows.Count)
    } catch {
        $msg = 'Trae：' + $_.Exception.Message
        [void]$errors.Add($msg)
        Write-Log $msg 'ERROR'
    }

    $errText = $null
    if ($errors.Count -gt 0) { $errText = ($errors -join '；') }

    # 价格表未收录的模型：按档位估算成本，并在说明里点名
    $priceNotes = @()
    $estModels = [ordered]@{}
    foreach ($l in $allLogRows) {
        if ($null -eq $l) { continue }
        $basis = [string]$l.cost_basis
        if ($basis -ne 'family' -and $basis -ne 'default') { continue }
        $m = [string]$l.model
        if ([string]::IsNullOrWhiteSpace($m)) { continue }
        $estModels[$m] = $basis
    }
    if ($estModels.Count -gt 0) {
        $parts = @()
        foreach ($k in $estModels.Keys) {
            $how = if ($estModels[$k] -eq 'family') { '按同档位估算' } else { '按默认档估算' }
            $parts += ($k + '（' + $how + '）')
        }
        $priceNotes = @('价格表未收录以下模型，成本为估算值：' + ($parts -join '、') + '。可在 prices.json 的 models 里补充精确单价。')
    }

    $data = Build-Data -Rows $rows -GeneratedAt $generatedAt -LastSuccess $(if ($errText) { $prevSuccess } else { $generatedAt }) -LastError $errText -LastAttempt $generatedAt -Logs $logRows -PriceNotes $priceNotes
    Save-Data $data
    Write-Dashboard $data

    Write-Log ("完成：{0} 天有记录，总 token {1}，总请求 {2}，Trae 积分 {3}，美元成本 {4}" -f `
        $data.meta.active_days, $data.meta.total_tokens, $data.meta.total_requests, $data.meta.total_credits, $data.meta.total_cost_usd)
    if ($errText) { Write-Log ('存在错误：' + $errText) 'WARN' }
    Write-Log '===== Token Tracker 结束 ====='
} catch {
    Write-Log ("运行失败：{0}" -f $_.Exception.Message) 'ERROR'
    exit 1
} finally {
    if ($hasLock) { try { $mutex.ReleaseMutex() } catch { } }
    try { $mutex.Dispose() } catch { }
}
