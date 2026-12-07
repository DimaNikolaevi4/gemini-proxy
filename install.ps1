#Requires -Version 5.1
<#
.SYNOPSIS
  Устанавливает конфигурацию OpenCode + Gemini через Cloudflare AI Gateway на новой машине.
  Требует: local/secrets.txt (по образцу templates/secrets.example.txt).
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = $PSScriptRoot,
    [string]$OpenCodeConfigDir = "$env:USERPROFILE\.config\opencode"
)
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $RepoRoot) { $RepoRoot = 'E:\github\gemini-proxy' }

$ErrorActionPreference = "Stop"

function Fail($msg) { Write-Host "FAIL: $msg" -ForegroundColor Red; exit 1 }
function Ok($msg)   { Write-Host "OK:   $msg" -ForegroundColor Green }

# 1. Проверка secrets
$secretsPath = Join-Path $RepoRoot "local\secrets.txt"
if (-not (Test-Path $secretsPath)) {
    Fail "Не найден $secretsPath. Скопируй templates/secrets.example.txt в local/secrets.txt и заполни."
}
$secrets = @{}
Get-Content $secretsPath | ForEach-Object {
    if ($_ -match '^\s*#' -or $_ -match '^\s*$') { return }
    $kv = $_ -split '=', 2
    if ($kv.Count -eq 2) { $secrets[$kv[0].Trim()] = $kv[1].Trim() }
}
foreach ($k in 'KEY_1','KEY_2','KEY_3','TOKEN_DEFAULT','TOKEN_GW2','TOKEN_GW3','ACCOUNT_ID') {
    if (-not $secrets[$k]) { Fail "В local/secrets.txt отсутствует $k" }
}
Ok "secrets.txt прочитан, 7 полей"

# 2. User-level переменные окружения
[Environment]::SetEnvironmentVariable('GEMINI_API_KEY',   $secrets['KEY_1'],          'User')
[Environment]::SetEnvironmentVariable('GEMINI_API_KEY_2', $secrets['KEY_2'],          'User')
[Environment]::SetEnvironmentVariable('GEMINI_API_KEY_3', $secrets['KEY_3'],          'User')
[Environment]::SetEnvironmentVariable('CF_AIG_TOKEN',     $secrets['TOKEN_DEFAULT'],  'User')
[Environment]::SetEnvironmentVariable('CF_AIG_TOKEN_GW2', $secrets['TOKEN_GW2'],      'User')
[Environment]::SetEnvironmentVariable('CF_AIG_TOKEN_GW3', $secrets['TOKEN_GW3'],      'User')
Ok "6 переменных окружения записаны на уровне User"

# 3. Копирование ключей и токенов в local/ (для {file:...} и quota-check)
$fileMap = @{
    "cf-aig-token.txt"     = $secrets['TOKEN_DEFAULT']
    "cf-aig-token-gw2.txt" = $secrets['TOKEN_GW2']
    "cf-aig-token-gw3.txt" = $secrets['TOKEN_GW3']
    "key1.txt"             = $secrets['KEY_1']
    "key2.txt"             = $secrets['KEY_2']
    "key3.txt"             = $secrets['KEY_3']
    "token1.txt"           = $secrets['TOKEN_DEFAULT']
    "token2.txt"           = $secrets['TOKEN_GW2']
    "token3.txt"           = $secrets['TOKEN_GW3']
}
foreach ($name in $fileMap.Keys) {
    $path = Join-Path $RepoRoot "local\$name"
    Set-Content -Path $path -Value $fileMap[$name] -NoNewline -Encoding UTF8
}
Ok "9 файлов ключей/токенов записаны в local/"

# 4. Рендер конфигов OpenCode из шаблонов
if (-not (Test-Path $OpenCodeConfigDir)) { New-Item -ItemType Directory -Path $OpenCodeConfigDir -Force | Out-Null }

function Render-Template($src, $dst) {
    $content = Get-Content $src -Raw
    $repoRootNorm = ($RepoRoot -replace '\\','/')
    $content = $content -replace '\{\{ACCOUNT_ID\}\}', $secrets['ACCOUNT_ID']
    $content = $content -replace '\{\{REPO_ROOT\}\}', $repoRootNorm
    $content = $content -replace '\{\{KEY_1\}\}', $secrets['KEY_1']
    $content = $content -replace '\{\{KEY_2\}\}', $secrets['KEY_2']
    $content = $content -replace '\{\{KEY_3\}\}', $secrets['KEY_3']
    $content = $content -replace '\{\{TOKEN_DEFAULT\}\}', $secrets['TOKEN_DEFAULT']
    $content = $content -replace '\{\{TOKEN_GW2\}\}', $secrets['TOKEN_GW2']
    $content = $content -replace '\{\{TOKEN_GW3\}\}', $secrets['TOKEN_GW3']
    if (Test-Path $dst) {
        $bak = "$dst.bak-$(Get-Date -Format yyyyMMdd-HHmmss)"
        Copy-Item $dst $bak
        Write-Host "BACKUP: $bak"
    }
    Set-Content -Path $dst -Value $content -Encoding UTF8 -NoNewline
}

Render-Template (Join-Path $RepoRoot "templates\opencode.json.template")          (Join-Path $OpenCodeConfigDir "opencode.json")
Render-Template (Join-Path $RepoRoot "templates\rate-limit-fallback.json.template") (Join-Path $OpenCodeConfigDir "rate-limit-fallback.json")
Ok "Конфиги OpenCode отрендерены"

# 5. Валидация JSON
Get-Content (Join-Path $OpenCodeConfigDir "opencode.json") -Raw | ConvertFrom-Json | Out-Null
Get-Content (Join-Path $OpenCodeConfigDir "rate-limit-fallback.json") -Raw | ConvertFrom-Json | Out-Null
Ok "JSON валиден"

# 6. Проверка OpenCode CLI
$oc = Get-Command opencode -ErrorAction SilentlyContinue
if (-not $oc) {
    Write-Host "WARN: opencode не найден в PATH. Установи OpenCode и перезапусти проверку." -ForegroundColor Yellow
} else {
    Ok "opencode найден: $($oc.Source)"
}

Write-Host ""
Write-Host "Установка завершена. Дальше:" -ForegroundColor Cyan
Write-Host "  1. Закрой и открой новый терминал (чтобы подхватились User env vars)."
Write-Host "  2. Запусти: powershell -File $RepoRoot\verify.ps1"



