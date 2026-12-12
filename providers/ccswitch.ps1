# cc-switch 用量账本读取（只读）
# 数据窗口：rollups 2026-10-06 ~ 2026-11-06；请求日志 2026-11-07 起

function ConvertTo-Double {
    param($Value)
    if ($null -eq $Value) { return 0.0 }
    try { return [double]$Value } catch { return 0.0 }
}

function ConvertTo-Long {
    param($Value)
    if ($null -eq $Value) { return 0L }
    try { return [long]$Value } catch { return 0L }
}

function Get-CcSwitchAgent {
    param([string]$AppType)
    switch ($AppType) {
        'codex' { return 'Codex' }
        'claude-desktop' { return 'Claude' }
        'claude' { return 'Claude' }
        'dsh' { return 'dsh' }
        default { return $AppType }
    }
}

function Get-CcSwitchSubSource {
    param([string]$AppType)
    switch ($AppType) {
        'claude-desktop' { return 'Claude Desktop' }
        'claude' { return 'Claude Code' }
        default { return '' }
    }
}

function Get-CcSwitchUsage {
    param(
        [Parameter(Mandatory = $true)][string]$DbPath,
        [string]$RollupStart = '2026-10-06',
        [string]$RollupEnd = '2026-11-06',
        [string]$LogStart = '2026-11-07'
    )
    if (-not (Test-Path -LiteralPath $DbPath)) {
        throw "未找到 cc-switch 数据库：$DbPath"
    }

    $rows = New-Object System.Collections.ArrayList

    # 1) 按日聚合表（历史窗口）
    $sqlRoll = @"
select date as d, app_type, model,
       sum(request_count) as req,
       sum(input_tokens) as inp,
       sum(output_tokens) as outp,
       sum(cache_read_tokens) as cr,
       sum(cache_creation_tokens) as cc,
       sum(total_cost_usd) as cost,
       max(input_token_semantics) as sem
from usage_daily_rollups
where date >= '$RollupStart' and date <= '$RollupEnd'
group by date, app_type, model
"@
    foreach ($r in @(Invoke-SqliteQuery -Path $DbPath -Sql $sqlRoll)) {
        $app = [string]$r.app_type
        $agent = Get-CcSwitchAgent $app
        $model = [string]$r.model
        if ([string]::IsNullOrWhiteSpace($model)) { $model = '未标注模型' }
        $sem = [int](ConvertTo-Long $r.sem)
        $inp = ConvertTo-Long $r.inp
        $outp = ConvertTo-Long $r.outp
        $cr = ConvertTo-Long $r.cr
        $cc = ConvertTo-Long $r.cc
        # rollups 的 input 已排除缓存（semantics=2）
        $tokens = $inp + $outp + $cr + $cc
        $promptBase = $(if ($sem -eq 1) { $inp } else { $inp + $cr + $cc })
        [void]$rows.Add(@{
            date = [string]$r.d
            agent = $agent
            model = $model
            tokens = $tokens
            input = $inp
            output = $outp
            cache_read = $cr
            cache_creation = $cc
            prompt_base = $promptBase
            requests = [int](ConvertTo-Long $r.req)
            sessions = 0
            cost_usd = (ConvertTo-Double $r.cost)
            credits = $null
            cost_cny = $null
            estimated = $false
            source = 'ccswitch-rollup'
            note = (Get-CcSwitchSubSource $app)
        })
    }

    # 2) 请求日志（近期窗口）
    $logStartDt = [datetime]::ParseExact($LogStart, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    $logStartEpoch = [long]([datetimeoffset]::new($logStartDt, [TimeSpan]::FromHours(8)).ToUnixTimeSeconds())
    $sqlLog = @"
select date(created_at, 'unixepoch', '+8 hours') as d, app_type, model,
       count(*) as req,
       sum(input_tokens) as inp,
       sum(output_tokens) as outp,
       sum(cache_read_tokens) as cr,
       sum(cache_creation_tokens) as cc,
       sum(total_cost_usd) as cost,
       max(input_token_semantics) as sem
from proxy_request_logs
where created_at >= $logStartEpoch
group by d, app_type, model
"@
    foreach ($r in @(Invoke-SqliteQuery -Path $DbPath -Sql $sqlLog)) {
        $app = [string]$r.app_type
        $agent = Get-CcSwitchAgent $app
        $model = [string]$r.model
        if ([string]::IsNullOrWhiteSpace($model)) { $model = '未标注模型' }
        $sem = [int](ConvertTo-Long $r.sem)
        $inp = ConvertTo-Long $r.inp
        $outp = ConvertTo-Long $r.outp
        $cr = ConvertTo-Long $r.cr
        $cc = ConvertTo-Long $r.cc
        if ($sem -eq 1) {
            # input 已包含缓存，避免重复计算
            $tokens = $inp + $outp
        } else {
            $tokens = $inp + $outp + $cr + $cc
        }
        $promptBase = $(if ($sem -eq 1) { $inp } else { $inp + $cr + $cc })
        [void]$rows.Add(@{
            date = [string]$r.d
            agent = $agent
            model = $model
            tokens = $tokens
            input = $inp
            output = $outp
            cache_read = $cr
            cache_creation = $cc
            prompt_base = $promptBase
            requests = [int](ConvertTo-Long $r.req)
            sessions = 0
            cost_usd = (ConvertTo-Double $r.cost)
            credits = $null
            cost_cny = $null
            estimated = $false
            source = 'ccswitch-log'
            note = (Get-CcSwitchSubSource $app)
        })
    }

    return $rows
}


