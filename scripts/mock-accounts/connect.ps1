# 지금 떠 있는 pitwall 서버(runtime.json)에 모의 Jira(cloud)·GitLab 계정을 붙인다. 개발용.
# 먼저 mock_server.py를 띄운다. 토큰은 가짜 값이고 Windows 자격 증명 관리자에 들어간다(계정을 지우면 같이 지워진다).
# 토큰(runtime.json)은 화면에 찍지 않는다.
param([int]$Port = 47110)

$home_ = if ($env:PITWALL_HOME) { $env:PITWALL_HOME } else { Join-Path $env:USERPROFILE '.pitwall' }
$rt = Get-Content (Join-Path $home_ 'runtime.json') -Raw | ConvertFrom-Json
$api = "http://127.0.0.1:$($rt.port)/api/accounts"
$headers = @{ Authorization = "Bearer $($rt.token)" }
$base = "http://127.0.0.1:$Port"

$existing = (Invoke-RestMethod -Uri $api -Headers $headers).accounts | Where-Object { $_.base_url -eq $base }
$bodies = @(
    @{ provider = 'jira'; kind = 'cloud'; base_url = $base; email = 'tester@example.com'; token = 'mock-token'; label = '모의 Jira'; allow_insecure = $true },
    @{ provider = 'gitlab'; base_url = $base; token = 'mock-token'; label = '모의 GitLab'; allow_insecure = $true }
)
foreach ($b in $bodies) {
    if ($existing | Where-Object { $_.provider -eq $b.provider }) { "$($b.provider): 이미 연결됨"; continue }
    $json = [System.Text.Encoding]::UTF8.GetBytes(($b | ConvertTo-Json -Compress))
    $r = Invoke-RestMethod -Method Post -Uri $api -Headers $headers -ContentType 'application/json; charset=utf-8' -Body $json
    "$($b.provider): 연결됨 (id $($r.id))"
}
