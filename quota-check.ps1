param(
    [string]$ConfigPath = "$env:USERPROFILE\.config\opencode\opencode.json",
    [string]$OutputPath = "E:\github\gemini-proxy\models-status.json"
)

$ErrorActionPreference = "Continue"
$acc = '43b8d91b89ed5dfb5f02f2777ddb1f59'

$lines = Get-Content 'E:\github\Gemini.txt' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
$providers = @(
    @{ provider='gemini-gw';  gateway='default'; key=$lines[1];  token=(Get-Content 'E:\github\gemini-proxy\local\cf-aig-token.txt' -Raw).Trim() },
    @{ provider='gemini-gw2'; gateway='gw2';     key=$lines[9];  token=(Get-Content 'E:\github\gemini-proxy\local\cf-aig-token-gw2.txt' -Raw).Trim() },
    @{ provider='gemini-gw3'; gateway='gw3';     key=$lines[17]; token=(Get-Content 'E:\github\gemini-proxy\local\cf-aig-token-gw3.txt' -Raw).Trim() }
)

$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json
$bodyFile = Join-Path $env:TEMP 'gemini-quota-body.json'
'{"contents":[{"role":"user","parts":[{"text":"ping"}]}]}' | Set-Content -Path $bodyFile -Encoding ASCII -NoNewline

$results = @()
foreach ($p in $providers) {
    $provName = $p.provider
    $provNode = $config.provider.$provName
    if (-not $provNode) { continue }
    $models = $provNode.models.PSObject.Properties.Name
    foreach ($m in $models) {
        $short = $m -replace '^google-ai-studio/', ''
        $url = "https://gateway.ai.cloudflare.com/v1/$acc/$($p.gateway)/google-ai-studio/v1beta/models/$short" + ":generateContent"
        $http = curl.exe -sS -o NUL -w "%{http_code}" $url `
            -H "Content-Type: application/json" `
            -H "x-goog-api-key: $($p.key)" `
            -H "cf-aig-authorization: Bearer $($p.token)" `
            --data-binary "@$bodyFile" 2>$null
        $status = switch ($http) {
            "200" { "OK" }
            "429" { "RATE_LIMIT" }
            "404" { "NOT_FOUND" }
            default { "HTTP_$http" }
        }
        $results += [pscustomobject]@{ provider = $provName; gateway = $p.gateway; model = $m; http = $http; status = $status; checked = (Get-Date -Format "o") }
    }
}

$results | ConvertTo-Json -Depth 5 | Set-Content $OutputPath -Encoding UTF8
$results | Format-Table -AutoSize
Write-Host "Saved to $OutputPath"
