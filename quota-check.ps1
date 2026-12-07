param(
    [string]$ConfigPath = "$env:USERPROFILE\.config\opencode\opencode.json",
    [string]$OutputPath = "E:\github\gemini-proxy\models-status.json"
)

$ErrorActionPreference = "Continue"
$key = (Get-Content 'E:\github\Gemini.txt' | Select-Object -Index 1).Trim()
$token = (Get-Content 'E:\github\gemini-proxy\local\cf-aig-token.txt' -Raw).Trim()
$acc = '43b8d91b89ed5dfb5f02f2777ddb1f59'
$gw = 'default'

$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json
$models = $config.provider.'gemini-gw'.models.PSObject.Properties.Name

$bodyFile = Join-Path $env:TEMP 'gemini-quota-body.json'
'{"contents":[{"role":"user","parts":[{"text":"ping"}]}]}' | Set-Content -Path $bodyFile -Encoding ASCII -NoNewline

$results = @()
foreach ($m in $models) {
    $short = $m -replace '^google-ai-studio/', ''
    $url = "https://gateway.ai.cloudflare.com/v1/$acc/$gw/google-ai-studio/v1beta/models/$short" + ":generateContent"
    $http = curl.exe -sS -o NUL -w "%{http_code}" $url `
        -H "Content-Type: application/json" `
        -H "x-goog-api-key: $key" `
        -H "cf-aig-authorization: Bearer $token" `
        --data-binary "@$bodyFile" 2>$null
    $status = switch ($http) {
        "200" { "OK" }
        "429" { "RATE_LIMIT" }
        "404" { "NOT_FOUND" }
        default { "HTTP_$http" }
    }
    $results += [pscustomobject]@{ model = $m; http = $http; status = $status; checked = (Get-Date -Format "o") }
}

$results | ConvertTo-Json -Depth 5 | Set-Content $OutputPath -Encoding UTF8
$results | Format-Table -AutoSize
Write-Host "Saved to $OutputPath"
