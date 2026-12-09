#Requires -Version 5.1
<#
.SYNOPSIS
  Проверяет конфигурацию Gemini через Cloudflare AI Gateway: файлы секретов,
  конфиг OpenCode V2 и фактический ответ шлюзов в формате, которым ходит OpenCode.

.DESCRIPTION
  Ничего не меняет. Возвращает код 1, если хотя бы одна проверка провалилась.
  Ответ 503 (временная перегрузка модели у Gemini) не считается провалом сразу:
  шлюз опрашивается до трёх раз с паузой 5 секунд.

.PARAMETER SkipNetwork
  Не ходить в шлюзы (не расходовать квоту). Проверяются только конфиг и файлы.
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = $PSScriptRoot,
    [string]$OpenCodeConfigDir = "$env:USERPROFILE\.config\opencode",
    [switch]$SkipNetwork
)
if (-not $RepoRoot) { $RepoRoot = $PSScriptRoot }
$RepoRoot = (Resolve-Path $RepoRoot).Path

$ErrorActionPreference = "Continue"
$fail = 0

function Check($name, $ok, $detail = "") {
    if ($ok) { Write-Host "[PASS] $name $detail" -ForegroundColor Green }
    else     { Write-Host "[FAIL] $name $detail" -ForegroundColor Red; $script:fail++ }
}

function Read-Secret($name) {
    $path = Join-Path $RepoRoot "local\$name"
    if (-not (Test-Path $path)) { return $null }
    return ([IO.File]::ReadAllText($path)).Trim()
}

# 1. Файлы ключей и токенов (без BOM: {file:...} читает файл целиком)
foreach ($f in 'key1.txt','key2.txt','key3.txt','token1.txt','token2.txt','token3.txt') {
    $path = Join-Path $RepoRoot "local\$f"
    $exists = Test-Path $path
    $bytes = if ($exists) { [IO.File]::ReadAllBytes($path) } else { @() }
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $len = if ($exists) { ([IO.File]::ReadAllText($path)).Trim().Length } else { 0 }
    Check "file local/$f" ($exists -and $len -gt 20 -and -not $hasBom) "(exists=$exists, len=$len, bom=$hasBom)"
}

# 2. Конфиг OpenCode: провайдеры и ссылки на файлы
$cfgPath = Join-Path $OpenCodeConfigDir "opencode.json"
$cfg = $null
$valid = $false
if (Test-Path $cfgPath) {
    try { $cfg = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8) | ConvertFrom-Json; $valid = $true } catch {}
}
Check "config opencode.json" ($valid) "($cfgPath)"

if ($valid) {
    foreach ($id in 'gemini-gw','gemini-gw2','gemini-gw3') {
        $p = $cfg.providers.$id
        $ok = $null -ne $p -and $p.package -eq '@opencode/ai/providers/openai-compatible' `
              -and $p.settings.baseURL -match '/compat$' `
              -and $p.settings.apiKey -match '\{file:.*key\d\.txt\}' `
              -and $p.headers.'cf-aig-authorization' -match '\{file:.*token\d\.txt\}'
        Check "provider $id" $ok "(package=$($p.package), models=$(@($p.models.PSObject.Properties.Name).Count))"
    }

    # модель по умолчанию должна существовать в конфиге
    $rootModel = $cfg.model
    $rootOk = $false
    if ($rootModel -match '^([^/]+)/(.+)$') {
        $rootProv = $matches[1]
        $rootId = $matches[2]
        $rootOk = $null -ne $cfg.providers.$rootProv -and `
                  $null -ne $cfg.providers.$rootProv.models.PSObject.Properties[$rootId]
    }
    Check "default model $rootModel" $rootOk

    # Cloudflare Workers AI: свой аккаунт и токен в файле
    if ($cfg.providers.'cf-workers') {
        $cf = $cfg.providers.'cf-workers'
        $cfKeyOk = $false
        if ($cf.settings.apiKey -match '^\{file:(.+)\}$') { $cfKeyOk = Test-Path $matches[1] }
        $cfOk = $cf.package -eq '@opencode/ai/providers/openai-compatible' `
                -and $cf.settings.baseURL -match '/ai/v1$' `
                -and $cfKeyOk `
                -and @($cf.models.PSObject.Properties.Name).Count -gt 0
        Check "provider cf-workers" $cfOk "(account=$($cf.settings.baseURL -replace '.*/accounts/([0-9a-f]+)/.*','$1'), models=$(@($cf.models.PSObject.Properties.Name).Count), keyFile=$cfKeyOk)"
    }
}

# 3. Фактический ответ шлюзов в формате OpenAI (как ходит OpenCode)
if ($SkipNetwork) {
    Write-Host "[SKIP] сетевые проверки шлюзов (-SkipNetwork)" -ForegroundColor DarkGray
}
else {
    $gwMap = @(
        @{ gateway = 'default'; key = (Read-Secret 'key1.txt'); token = (Read-Secret 'token1.txt') },
        @{ gateway = 'gw2';     key = (Read-Secret 'key2.txt'); token = (Read-Secret 'token2.txt') },
        @{ gateway = 'gw3';     key = (Read-Secret 'key3.txt'); token = (Read-Secret 'token3.txt') }
    )
    $acc = if ($valid -and $cfg.providers.'gemini-gw'.settings.baseURL -match '/v1/([0-9a-f]+)/') { $matches[1] } else { $null }
    if (-not $acc) { $acc = '43b8d91b89ed5dfb5f02f2777ddb1f59' }

    $bodyFile = Join-Path $env:TEMP 'gemini-verify-body.json'
    '{"model":"google-ai-studio/gemini-flash-lite-latest","messages":[{"role":"user","content":"ping"}]}' |
        Set-Content -Path $bodyFile -Encoding ASCII -NoNewline

    foreach ($g in $gwMap) {
        if (-not $g.key -or -not $g.token) {
            Check "gateway $($g.gateway)" $false "(нет ключа/токена в local/)"
            continue
        }
        $url = "https://gateway.ai.cloudflare.com/v1/$acc/$($g.gateway)/compat/chat/completions"
        # 503 у Gemini — это перегрузка модели, а не битый ключ/токен,
        # поэтому повторяем запрос, прежде чем записывать провал проверки.
        $attempts = 3
        $http = ''
        for ($i = 1; $i -le $attempts; $i++) {
            $http = curl.exe -sS -o NUL -w "%{http_code}" $url `
                -H "Content-Type: application/json" `
                -H "Authorization: Bearer $($g.key)" `
                -H "cf-aig-authorization: Bearer $($g.token)" `
                --data-binary "@$bodyFile" 2>$null
            if ($http -ne '503' -or $i -eq $attempts) { break }
            Start-Sleep -Seconds 5
        }
        $detail = if ($http -eq '200' -and $i -gt 1) { "(HTTP=$http, попытка $i из $attempts)" } else { "(HTTP=$http)" }
        Check "gateway $($g.gateway) compat" ($http -eq '200') $detail
    }
}

# 4. Fallback-плагин (необязателен, но если подключён — проверяем цепочку)
$cfgPlugins = @()
if ($valid -and $cfg.PSObject.Properties['plugins']) {
    $cfgPlugins = @($cfg.plugins | ForEach-Object {
        if ($_ -is [string]) {
            $s = $_.Trim()
            $i = $s.LastIndexOf('@')
            if ($i -gt 0) { $s.Substring(0, $i) } else { $s }
        }
        elseif ($_.package) { $_.package }
        else { '' }
    })
}
$hasFallbackPlugin = $cfgPlugins -contains '@azumag/opencode-rate-limit-fallback'
Check "plugin rate-limit-fallback" $hasFallbackPlugin "(declared=$hasFallbackPlugin)"

$fbPath = Join-Path $OpenCodeConfigDir "rate-limit-fallback.json"
if ($hasFallbackPlugin) {
    $fbValid = $false
    $fb = $null
    if (Test-Path $fbPath) {
        try { $fb = [IO.File]::ReadAllText($fbPath, [Text.Encoding]::UTF8) | ConvertFrom-Json; $fbValid = $true } catch {}
    }
    Check "config rate-limit-fallback.json" $fbValid "($fbPath)"

    if ($fbValid) {
        $chain = @($fb.fallbackModels)
        $unknown = @($chain | Where-Object {
            $p = $cfg.providers.($_.providerID)
            $null -eq $p -or $null -eq $p.models.PSObject.Properties[$_.modelID]
        })
        Check "fallback chain ($($chain.Count) links)" ($chain.Count -gt 0 -and $unknown.Count -eq 0) `
            "(unknown links: $($unknown.Count))"
    }

    # Реально загруженная сборка: V1 в V2 не работает, нужен dist/v2.js
    $cacheRoot = Join-Path $env:USERPROFILE ".cache\opencode\npm\@azumag"
    $v2 = Get-ChildItem -Path $cacheRoot -Recurse -Filter 'v2.js' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match 'opencode-rate-limit-fallback' } | Select-Object -First 1
    if ($v2) {
        $ver = if ($v2.FullName -match 'rate-limit-fallback@([0-9][^\\/]*)') { $matches[1] } else { '?' }
        Check "plugin build is V2 (dist/v2.js)" $true "(v$ver)"
    }
    else {
        Write-Host "[WARN] сборка плагина ещё не в кэше: запусти OpenCode один раз" -ForegroundColor Yellow
    }
}

# 5. Вспомогательные скрипты
Check "quota-check.ps1" (Test-Path (Join-Path $RepoRoot "quota-check.ps1"))

Write-Host ""
if ($fail -eq 0) { Write-Host "RESULT: OK" -ForegroundColor Green; exit 0 }
else             { Write-Host "RESULT: FAIL ($fail)" -ForegroundColor Red; exit 1 }
