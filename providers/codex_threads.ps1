# Codex 本地线程库（state_5.sqlite）读取
# 只用于 cc-switch 覆盖不到的早期窗口（2026-09-05 ~ 2026-10-05），按线程创建日归档

function Get-CodexThreadUsage {
    param(
        [Parameter(Mandatory = $true)][string]$DbPath,
        [string]$StartDate = '2026-09-05',
        [string]$EndDateExclusive = '2026-10-06'
    )
    if (-not (Test-Path -LiteralPath $DbPath)) {
        throw "未找到 Codex 线程库：$DbPath"
    }

    $cst = [TimeSpan]::FromHours(8)
    $startDt = [datetime]::ParseExact($StartDate, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    $endDt = [datetime]::ParseExact($EndDateExclusive, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    $startEpoch = [long]([datetimeoffset]::new($startDt, $cst).ToUnixTimeSeconds())
    $endEpoch = [long]([datetimeoffset]::new($endDt, $cst).ToUnixTimeSeconds())

    $sql = @"
select created_at, model, tokens_used
from threads
where created_at >= $startEpoch and created_at < $endEpoch and tokens_used > 0
order by created_at
"@

    $rows = New-Object System.Collections.ArrayList
    foreach ($r in @(Invoke-SqliteQuery -Path $DbPath -Sql $sql)) {
        $created = [long]$r.created_at
        $model = [string]$r.model
        if ([string]::IsNullOrWhiteSpace($model)) { $model = '未标注模型' }
        $date = [DateTimeOffset]::FromUnixTimeSeconds($created).ToOffset($cst).ToString('yyyy-MM-dd')
        $tokens = [long]$r.tokens_used
        [void]$rows.Add(@{
            date = $date
            agent = 'Codex'
            model = $model
            tokens = $tokens
            input = $null
            output = $null
            cache_read = $null
            cache_creation = $null
            requests = 1
            sessions = 1
            cost_usd = $null
            credits = $null
            cost_cny = $null
            estimated = $true
            source = 'codex-thread'
            note = '线程级累计值'
        })
    }
    return $rows
}
