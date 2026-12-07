#Requires -Version 5.1
<#
.SYNOPSIS
  Проверяет работоспособность конфигурации: env vars, наличие конфигов, доступность моделей, fallback.
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = $PSScriptRoot,
    [string]$OpenCodeConfigDir = "$env:USERPROFILE\.config\opencode"
)
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $RepoRoot) { $RepoRoot = 'E:\github\gemini-proxy' }
$ErrorActionPreference = "Continue"
$fail = 0

function Check($name, $ok, $detail = "") {
    if ($ok) { Write-Host "[PASS] $name $detail" -ForegroundColor Green }
    else     { Write-Host "[FAIL] $name $detail" -ForegroundColor Red; $script:fail++ }
}

# 1. Env vars
foreach ($v in 'GEMINI_API_KEY','GEMINI_API_KEY_2','GEMINI_API_KEY_3','CF_AIG_TOKEN','CF_AIG_TOKEN_GW2','CF_AIG_TOKEN_GW3') {
    $val = [Environment]::GetEnvironmentVariable($v, 'User')
    Check "env $v" ($val -and $val.Length -gt 0) "(len=$($val.Length))"
}

# 2. Конфиги
foreach ($f in 'opencode.json','rate-limit-fallback.json') {
    $p = Join-Path $OpenCodeConfigDir $f
    $exists = Test-Path $p
    $valid = $false
    if ($exists) {
        try { Get-Content $p -Raw | ConvertFrom-Json | Out-Null; $valid = $true } catch {}
    }
    Check "config $f" ($exists -and $valid) "(exists=$exists, json_valid=$valid)"
}

# 3. CLI
$oc = Get-Command opencode -ErrorAction SilentlyContinue
if (-not $oc) {
    $fallback = "$env:LOCALAPPDATA\Programs\ai.opencode.desktop\resources\opencode-cli.exe"
    if (Test-Path $fallback) { $oc = [pscustomobject]@{ Source = $fallback } }
}
Check "opencode in PATH" ($null -ne $oc) "($($oc.Source))"

# 4. Quota check
$q = Join-Path $RepoRoot "quota-check.ps1"
Check "quota-check.ps1 exists" (Test-Path $q)

# 5. Пробный вызов через шлюз (один, чтобы не жечь квоту)
$key = $env:GEMINI_API_KEY
$tok = $env:CF_AIG_TOKEN
if (-not $key) { $key = [Environment]::GetEnvironmentVariable('GEMINI_API_KEY','User') }
if (-not $tok) { $tok = [Environment]::GetEnvironmentVariable('CF_AIG_TOKEN','User') }
if ($key -and $tok) {
    $acc = '43b8d91b89ed5dfb5f02f2777ddb1f59'
    $body = '{"contents":[{"role":"user","parts":[{"text":"ping"}]}]}'
    $bodyFile = Join-Path $env:TEMP 'gemini-verify-body.json'
    $body | Set-Content -Path $bodyFile -Encoding ASCII -NoNewline
    $url = "https://gateway.ai.cloudflare.com/v1/$acc/default/google-ai-studio/v1beta/models/gemini-flash-lite-latest:generateContent"
    $http = curl.exe -sS -o NUL -w "%{http_code}" $url `
        -H "Content-Type: application/json" -H "x-goog-api-key: $key" `
        -H "cf-aig-authorization: Bearer $tok" --data-binary "@$bodyFile" 2>$null
    Check "gateway ping (default/flash-lite-latest)" ($http -eq '200') "(HTTP=$http)"
} else {
    Check "gateway ping (default/flash-lite-latest)" $false "(missing key/token in env)"
}

Write-Host ""
if ($fail -eq 0) { Write-Host "RESULT: OK" -ForegroundColor Green; exit 0 }
else             { Write-Host "RESULT: FAIL ($fail)" -ForegroundColor Red; exit 1 }
