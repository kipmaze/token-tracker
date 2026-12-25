# Trae 积分数据源
# 优先读取 05#points tracker 的 data.json（适配器）；缺失时回退到内置官方接口采集

$script:TraeApiUrl = 'https://api.trae.cn/trae/api/v1/pay/query_user_usage_group_by_session'
$script:TraeFirstUse = '2026-09-10'
$script:TraeCst = [TimeSpan]::FromHours(8)
$script:Trae05GeneratedAt = $null

# 与 Trae 客户端一致的固定密钥表
$script:TraeNme = [byte[]](82,9,106,213,48,54,165,56,191,64,163,158,129,243,215,251,124,227,57,130,155,47,255,135,52,142,67,68,196,222,233,203,84,123,148,50,166,194,35,61,238,76,149,11,66,250,195,78,8,46,161,102,40,217,36,178,118,91,162,73,109,139,209,37)
$script:TraeLme = [byte[]](31,221,168,51,136,7,199,49,177,18,16,89,39,128,236,95,96,81,127,169,25,181,74,13,45,229,122,159,147,201,156,239,160,224,59,77,174,42,245,176,200,235,187,60,131,83,153,97,23,43,4,126,186,119,214,38,225,105,20,99,85,33,12,125)

function Get-TraeFrom05 {
    param([Parameter(Mandatory = $true)][string]$DataPath)
    if (-not (Test-Path -LiteralPath $DataPath)) { throw "未找到 05 数据文件：$DataPath" }
    $raw = [System.IO.File]::ReadAllText($DataPath, [System.Text.Encoding]::UTF8)
    $obj = $raw | ConvertFrom-Json
    if ($null -eq $obj.PSObject.Properties['days']) { throw '05 数据文件缺少 days 字段' }
    if ($null -ne $obj.PSObject.Properties['meta'] -and $null -ne $obj.meta.PSObject.Properties['generated_at']) {
        $script:Trae05GeneratedAt = [string]$obj.meta.generated_at
    }

    $rows = New-Object System.Collections.ArrayList
    foreach ($dp in $obj.days.PSObject.Properties) {
        $date = [string]$dp.Name
        $day = $dp.Value
        if ($null -eq $day.PSObject.Properties['models']) { continue }
        foreach ($mp in $day.models.PSObject.Properties) {
            $m = $mp.Value
            $credits = 0.0
            $cost = 0.0
            $sessions = 0
            try { $credits = [double]$m.credits } catch { }
            try { $cost = [double]$m.cost } catch { }
            try { $sessions = [int]$m.sessions } catch { }
            if ($credits -eq 0 -and $cost -eq 0) { continue }
            # 新计费通道（2026-12-22 晚起）能拿到 token 明细；旧账单里的消息没有 token
            $tk = 0L; $inp = 0L; $outp = 0L; $crd = 0L; $cwr = 0L
            if ($null -ne $m.PSObject.Properties['tokens'] -and $null -ne $m.tokens) { $tk = [long]$m.tokens }
            if ($null -ne $m.PSObject.Properties['input'] -and $null -ne $m.input) { $inp = [long]$m.input }
            if ($null -ne $m.PSObject.Properties['output'] -and $null -ne $m.output) { $outp = [long]$m.output }
            if ($null -ne $m.PSObject.Properties['cache_read'] -and $null -ne $m.cache_read) { $crd = [long]$m.cache_read }
            if ($null -ne $m.PSObject.Properties['cache_creation'] -and $null -ne $m.cache_creation) { $cwr = [long]$m.cache_creation }
            $hasTok = ($tk -gt 0)
            $tokReq = 0
            if ($null -ne $m.PSObject.Properties['token_requests'] -and $null -ne $m.token_requests) { $tokReq = [int]$m.token_requests }
            [void]$rows.Add(@{
                date = $date
                agent = 'Trae'
                model = [string]$mp.Name
                tokens = $(if ($hasTok) { $tk } else { $null })
                input = $(if ($hasTok) { $inp } else { $null })
                output = $(if ($hasTok) { $outp } else { $null })
                cache_read = $(if ($hasTok) { $crd } else { $null })
                cache_creation = $(if ($hasTok) { $cwr } else { $null })
                prompt_base = $(if ($hasTok) { $inp } else { $null })
                requests = $sessions
                token_requests = $tokReq
                sessions = $sessions
                cost_usd = $null
                credits = $credits
                cost_cny = $cost
                estimated = $false
                source = 'trae-05'
                note = '积分/人民币'
            })
        }
    }
    return $rows
}

function Get-TraeSha512 {
    param([byte[]]$Data)
    $sha = [System.Security.Cryptography.SHA512]::Create()
    try { return $sha.ComputeHash($Data) } finally { $sha.Dispose() }
}

function Test-TraeBytesEqual {
    param([byte[]]$A, [byte[]]$B)
    if ($A.Length -ne $B.Length) { return $false }
    for ($i = 0; $i -lt $A.Length; $i++) { if ($A[$i] -ne $B[$i]) { return $false } }
    return $true
}

function ConvertFrom-TraeBlob {
    param([byte[]]$Blob)
    $header = [byte[]](116,99,5,16,0,0)
    if ($Blob.Length -lt 100) { throw '登录态数据长度异常' }
    for ($i = 0; $i -lt 6; $i++) { if ($Blob[$i] -ne $header[$i]) { throw '登录态格式已变化' } }
    $r = New-Object byte[] 32
    [Array]::Copy($Blob, 6, $r, 0, 32)
    $a = New-Object byte[] 64
    for ($i = 0; $i -lt 64; $i++) { $a[$i] = $script:TraeNme[$i] -bxor $script:TraeLme[$i] }
    $n = New-Object byte[] 128
    [Array]::Copy((Get-TraeSha512 $r), 0, $n, 0, 64)
    [Array]::Copy($a, 0, $n, 64, 64)
    $buf = New-Object byte[] 128
    [Array]::Copy((Get-TraeSha512 $n), 0, $buf, 0, 64)
    [Array]::Copy($n, 64, $buf, 64, 64)
    $key = New-Object byte[] 16
    $iv = New-Object byte[] 16
    [Array]::Copy($buf, 0, $key, 0, 16)
    [Array]::Copy($buf, 16, $iv, 0, 16)

    $ct = New-Object byte[] ($Blob.Length - 38)
    [Array]::Copy($Blob, 38, $ct, 0, $ct.Length)
    $aes = [System.Security.Cryptography.Aes]::Create()
    try {
        $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [System.Security.Cryptography.PaddingMode]::None
        $aes.Key = $key
        $aes.IV = $iv
        $dec = $aes.CreateDecryptor()
        try { $pt = $dec.TransformFinalBlock($ct, 0, $ct.Length) } finally { $dec.Dispose() }
    } finally { $aes.Dispose() }

    $pad = [int]$pt[$pt.Length - 1]
    if ($pad -lt 1 -or $pad -gt 16 -or $pad -gt $pt.Length) { throw '登录态解密填充异常' }
    $bodyLen = $pt.Length - $pad
    if ($bodyLen -lt 65) { throw '登录态解密长度异常' }
    $body = New-Object byte[] $bodyLen
    [Array]::Copy($pt, 0, $body, 0, $bodyLen)
    $expect = New-Object byte[] 64
    [Array]::Copy($body, 0, $expect, 0, 64)
    $payload = New-Object byte[] ($bodyLen - 64)
    [Array]::Copy($body, 64, $payload, 0, $payload.Length)
    if (-not (Test-TraeBytesEqual $expect (Get-TraeSha512 $payload))) { throw '登录态校验失败' }
    return [System.Text.Encoding]::UTF8.GetString($payload)
}

function Get-TraeToken {
    $path = Join-Path $env:APPDATA 'Trae CN\User\globalStorage\storage.json'
    if (-not (Test-Path -LiteralPath $path)) { throw "未找到 Trae 登录态：$path" }
    $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    $obj = $raw | ConvertFrom-Json
    $prop = $obj.PSObject.Properties['iCubeAuthInfo://icube.cloudide']
    if ($null -eq $prop -or [string]::IsNullOrWhiteSpace([string]$prop.Value)) { throw '请先登录 Trae CN' }
    $blob = [Convert]::FromBase64String([string]$prop.Value)
    $user = (ConvertFrom-TraeBlob $blob) | ConvertFrom-Json
    $token = [string]$user.token
    if ([string]::IsNullOrWhiteSpace($token)) { throw '登录态中未找到 token' }
    return $token
}

function Invoke-TraeUsageApi {
    param([string]$Token, [hashtable]$Payload)
    $json = $Payload | ConvertTo-Json -Compress
    $body = [System.Text.Encoding]::UTF8.GetBytes($json)
    $headers = @{
        'Authorization' = 'Cloud-IDE-JWT ' + $Token
        'X-User-Region' = 'CN'
    }
    return Invoke-RestMethod -Uri $script:TraeApiUrl -Method Post -Headers $headers -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 60
}

function Get-TraeUsageRows {
    param([string]$Token, [long]$StartTime, [long]$EndTime)
    $all = New-Object System.Collections.ArrayList
    $page = 1
    while ($page -le 500) {
        $payload = @{ start_time = $StartTime; end_time = $EndTime; page_size = 20; page_num = $page; usage_type = @(7) }
        $resp = Invoke-TraeUsageApi -Token $Token -Payload $payload
        $total = 0
        if ($null -ne $resp.PSObject.Properties['total']) { $total = [int]$resp.total }
        $chunk = @()
        if ($null -ne $resp.PSObject.Properties['user_usage_group_by_sessions']) { $chunk = @($resp.user_usage_group_by_sessions) }
        if ($chunk.Count -gt 0) { [void]$all.AddRange($chunk) }
        if ($chunk.Count -eq 0 -or $all.Count -ge $total) { break }
        $page++
    }
    return $all
}

function Get-TraeFromApi {
    param([string]$StartDate = $script:TraeFirstUse)
    $token = Get-TraeToken
    $startDt = [datetime]::ParseExact($StartDate, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    $startEpoch = [long]([datetimeoffset]::new($startDt, $script:TraeCst).ToUnixTimeSeconds())
    $endEpoch = [long][datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    $raw = @(Get-TraeUsageRows -Token $token -StartTime $startEpoch -EndTime $endEpoch)

    $agg = @{}
    foreach ($r in $raw) {
        if ($null -eq $r) { continue }
        $t = 0L
        try { $t = [long]$r.usage_time } catch { continue }
        if ($t -le 0) { continue }
        $date = [DateTimeOffset]::FromUnixTimeSeconds($t).ToOffset($script:TraeCst).ToString('yyyy-MM-dd')
        $credits = 0.0; $cost = 0.0
        if ($null -ne $r.credits_float) { $credits = [double]$r.credits_float }
        if ($null -ne $r.cost_money_float) { $cost = [double]$r.cost_money_float }
        $sid = [string]$r.session_id
        $model = [string]$r.model_name
        if ([string]::IsNullOrWhiteSpace($model)) {
            if ([string]$r.mode -eq 'Auto') { $model = 'Auto（自动选择）' } else { $model = '未标注模型' }
        }
        $key = $date + '|' + $model
        if (-not $agg.ContainsKey($key)) {
            $agg[$key] = @{ date = $date; model = $model; credits = 0.0; cost = 0.0; sessions = New-Object 'System.Collections.Generic.HashSet[string]' }
        }
        $agg[$key].credits += $credits
        $agg[$key].cost += $cost
        if ($sid) { [void]$agg[$key].sessions.Add($sid) }
    }

    $rows = New-Object System.Collections.ArrayList
    foreach ($k in $agg.Keys) {
        $x = $agg[$k]
        [void]$rows.Add(@{
            date = $x.date
            agent = 'Trae'
            model = $x.model
            tokens = $null
            input = $null
            output = $null
            cache_read = $null
            cache_creation = $null
            requests = $x.sessions.Count
            sessions = $x.sessions.Count
            cost_usd = $null
            credits = $x.credits
            cost_cny = $x.cost
            estimated = $false
            source = 'trae-api'
            note = '积分/人民币'
        })
    }
    return $rows
}

function Get-TraeUsage {
    param(
        [Parameter(Mandatory = $true)][string]$DataPath,
        [string]$Source = 'auto'
    )
    if ($Source -eq 'api') { return Get-TraeFromApi }
    if (Test-Path -LiteralPath $DataPath) {
        try {
            return Get-TraeFrom05 -DataPath $DataPath
        } catch {
            Write-Warning ('读取 05 数据失败，改用接口采集：' + $_.Exception.Message)
        }
    }
    return Get-TraeFromApi
}
