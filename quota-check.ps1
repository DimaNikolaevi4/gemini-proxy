<#
.SYNOPSIS
  Проверяет доступность моделей Gemini через три шлюза Cloudflare AI Gateway.

.DESCRIPTION
  Ключи и токены берутся из local/ (их же использует OpenCode через {file:...}),
  список моделей — из конфига OpenCode. Результат пишется в models-status.json
  рядом со скриптом. Пути не привязаны к конкретной машине.
#>
param(
    [string]$RepoRoot = $PSScriptRoot,
    [string]$ConfigPath = "$env:USERPROFILE\.config\opencode\opencode.json",
    [string]$OutputPath = "",
    [string]$AccountId = "43b8d91b89ed5dfb5f02f2777ddb1f59"
)

$ErrorActionPreference = "Continue"
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $RepoRoot) { $RepoRoot = 'E:\github\gemini-proxy' }
$RepoRoot = (Resolve-Path $RepoRoot).Path
if (-not $OutputPath) { $OutputPath = Join-Path $RepoRoot "models-status.json" }

function Read-Secret($name) {
    $path = Join-Path $RepoRoot "local\$name"
    if (-not (Test-Path $path)) { return $null }
    return ([IO.File]::ReadAllText($path)).Trim()
}

if (-not (Test-Path $ConfigPath)) {
    Write-Host "FAIL: не найден конфиг $ConfigPath" -ForegroundColor Red
    exit 1
}
$config = [IO.File]::ReadAllText($ConfigPath, [Text.Encoding]::UTF8) | ConvertFrom-Json

$gateways = @(
    @{ provider = 'gemini-gw';  gateway = 'default'; key = (Read-Secret 'key1.txt'); token = (Read-Secret 'token1.txt') },
    @{ provider = 'gemini-gw2'; gateway = 'gw2';     key = (Read-Secret 'key2.txt'); token = (Read-Secret 'token2.txt') },
    @{ provider = 'gemini-gw3'; gateway = 'gw3';     key = (Read-Secret 'key3.txt'); token = (Read-Secret 'token3.txt') }
)

$bodyFile = Join-Path $env:TEMP 'gemini-quota-body.json'
'{"contents":[{"role":"user","parts":[{"text":"ping"}]}]}' | Set-Content -Path $bodyFile -Encoding ASCII -NoNewline

$results = @()
foreach ($p in $gateways) {
    $provNode = $config.providers.$($p.provider)
    if (-not $provNode) { Write-Host "skip $($p.provider): нет в конфиге" -ForegroundColor DarkGray; continue }
    if (-not $p.key -or -not $p.token) { Write-Host "skip $($p.provider): нет файла ключа/токена" -ForegroundColor Yellow; continue }

    foreach ($m in $provNode.models.PSObject.Properties.Name) {
        $short = $m -replace '^google-ai-studio/', ''
        $url = "https://gateway.ai.cloudflare.com/v1/$AccountId/$($p.gateway)/google-ai-studio/v1beta/models/$short" + ":generateContent"
        $http = curl.exe -sS -o NUL -w "%{http_code}" $url `
            -H "Content-Type: application/json" `
            -H "x-goog-api-key: $($p.key)" `
            -H "cf-aig-authorization: Bearer $($p.token)" `
            --data-binary "@$bodyFile" 2>$null
        $status = switch ($http) {
            "200" { "OK" }
            "429" { "RATE_LIMIT" }
            "404" { "NOT_FOUND" }
            "401" { "UNAUTHORIZED" }
            default { "HTTP_$http" }
        }
        $results += [pscustomobject]@{
            provider = $p.provider
            gateway  = $p.gateway
            model    = $m
            http     = $http
            status   = $status
            checked  = (Get-Date -Format "o")
        }
    }
}

$results | ConvertTo-Json -Depth 5 | Set-Content $OutputPath -Encoding UTF8
$results | Format-Table -AutoSize
Write-Host "Saved to $OutputPath"
if (($results | Where-Object { $_.status -eq 'OK' }).Count -eq 0) { exit 1 }
