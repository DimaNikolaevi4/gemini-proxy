#Requires -Version 5.1
<#
.SYNOPSIS
  Устанавливает конфигурацию OpenCode V2 + Gemini через Cloudflare AI Gateway.
  Требует: local/secrets.txt (по образцу templates/secrets.example.txt).

.DESCRIPTION
  Создаёт local/*.txt (ключи и токены) без BOM, подставляет их в ~/.config/opencode/opencode.json
  через ссылки {file:...} и объединяет three провайдера gemini-gw / gemini-gw2 / gemini-gw3
  с уже существующим конфигом (mcp, другие провайдеры сохраняются).

  Переменные окружения (GEMINI_API_KEY, CF_AIG_TOKEN*) больше не используются:
  OpenCode V2 читает значения из файлов, поэтому env-переменные не нужны.

.PARAMETER SetDefaultModel
  Переключить модель по умолчанию на Gemini. Без флага существующее значение model сохраняется.

.PARAMETER EnableFallback
  Подключить плагин @azumag/opencode-rate-limit-fallback (сборка V2, по умолчанию
  2.1.1) и положить rate-limit-fallback.json с цепочкой gemini-gw / gw2 / gw3.

.PARAMETER FallbackPluginVersion
  Версия fallback-плагина. Нужна сборка из ветки opencode-v2: 1.x работает
  только с V1 API плагинов.

.PARAMETER CooldownMinutes
  Пауза перед повтором после исчерпания всей цепочки, минуты. 0 (по умолчанию) —
  взять из существующего rate-limit-fallback.json, а если файла нет — 15.
  Дальше плагин удваивает паузу при каждом новом исчерпании (потолок — 1 час).
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = $PSScriptRoot,
    [string]$OpenCodeConfigDir = "$env:USERPROFILE\.config\opencode",
    [switch]$SetDefaultModel,
    [switch]$EnableFallback,
    [string]$FallbackPluginVersion = '2.1.1',
    [int]$CooldownMinutes = 0
)
if (-not $RepoRoot) { $RepoRoot = $PSScriptRoot }
$RepoRoot = (Resolve-Path $RepoRoot).Path

$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

function Fail($msg) { Write-Host "FAIL: $msg" -ForegroundColor Red; exit 1 }
function Ok($msg)   { Write-Host "OK:   $msg" -ForegroundColor Green }

function Write-TextNoBom($path, $text) {
    [IO.File]::WriteAllText($path, $text, $Utf8NoBom)
}

function Merge-Json([object]$Base, [object]$Patch) {
    foreach ($prop in $Patch.PSObject.Properties) {
        $target = $Base.PSObject.Properties[$prop.Name]
        if ($null -eq $target) {
            $Base | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
        }
        elseif ($prop.Value -is [pscustomobject] -and $target.Value -is [pscustomobject]) {
            Merge-Json $target.Value $prop.Value
        }
        else {
            $target.Value = $prop.Value
        }
    }
}

# 1. Проверка secrets
$secretsPath = Join-Path $RepoRoot "local\secrets.txt"
if (-not (Test-Path $secretsPath)) {
    Fail "Не найден $secretsPath. Скопируй templates/secrets.example.txt в local/secrets.txt и заполни."
}
$secrets = @{}
([IO.File]::ReadAllText($secretsPath, [Text.Encoding]::UTF8) -split "`r?`n") | ForEach-Object {
    if ($_ -match '^\s*#' -or $_ -match '^\s*$') { return }
    $kv = $_ -split '=', 2
    if ($kv.Count -eq 2) { $secrets[$kv[0].Trim()] = $kv[1].Trim() }
}
foreach ($k in 'KEY_1','KEY_2','KEY_3','TOKEN_DEFAULT','TOKEN_GW2','TOKEN_GW3','ACCOUNT_ID') {
    if (-not $secrets[$k]) { Fail "В local/secrets.txt отсутствует $k" }
}
# Workers AI может жить в другом аккаунте Cloudflare, чем AI Gateway
$cfAccountId = if ($secrets['CF_ACCOUNT_ID']) { $secrets['CF_ACCOUNT_ID'] } else { $secrets['ACCOUNT_ID'] }
Ok "secrets.txt прочитан, 7 обязательных полей (CF_ACCOUNT_ID: $(if ($secrets['CF_ACCOUNT_ID']) { 'свой' } else { 'взят из ACCOUNT_ID' }))"
if (-not $secrets['CF_ACCOUNT_ID']) {
    Write-Host "[WARN] CF_ACCOUNT_ID не указан: в Workers AI подставлен ACCOUNT_ID от AI Gateway. Если это разные аккаунты, будет 401/403 - добавь CF_ACCOUNT_ID в local/secrets.txt (см. docs/cloudflare-workers-ai.md)." -ForegroundColor Yellow
}

# 2. Ключи и токены в local/ без BOM ({file:...} читает файл целиком)
$fileMap = [ordered]@{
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
$localDir = Join-Path $RepoRoot "local"
if (-not (Test-Path $localDir)) { New-Item -ItemType Directory -Path $localDir -Force | Out-Null }
foreach ($name in $fileMap.Keys) {
    Write-TextNoBom (Join-Path $localDir $name) $fileMap[$name]
}
Ok "9 файлов ключей/токенов записаны в local/ (UTF-8 без BOM)"

# Токен Workers AI: пишем только если он есть в secrets.txt, иначе оставляем файл как есть
$cfTokenPath = Join-Path $localDir "cf-workers-ai-token.txt"
if ($secrets['CF_WORKERS_TOKEN']) {
    Write-TextNoBom $cfTokenPath $secrets['CF_WORKERS_TOKEN']
    Ok "local/cf-workers-ai-token.txt записан из CF_WORKERS_TOKEN"
}
elseif (Test-Path $cfTokenPath) {
    Ok "local/cf-workers-ai-token.txt оставлен как есть (CF_WORKERS_TOKEN не задан)"
}
else {
    Write-Host "[WARN] Нет local/cf-workers-ai-token.txt: провайдер cf-workers не пройдёт авторизацию. Добавь CF_WORKERS_TOKEN=cfut_... в local/secrets.txt (токен из env CLOUDFLARE_API_TOKEN или E:\github\secrets\ai.txt)." -ForegroundColor Yellow
}

# 3. Рендер конфига OpenCode из шаблона (формат OpenCode V2)
if (-not (Test-Path $OpenCodeConfigDir)) { New-Item -ItemType Directory -Path $OpenCodeConfigDir -Force | Out-Null }

$repoRootNorm = ($RepoRoot -replace '\\','/')
$content = [IO.File]::ReadAllText((Join-Path $RepoRoot "templates\opencode.json.template"), [Text.Encoding]::UTF8)
$content = $content -replace '\{\{ACCOUNT_ID\}\}', $secrets['ACCOUNT_ID']
$content = $content -replace '\{\{CF_ACCOUNT_ID\}\}', $cfAccountId
$content = $content -replace '\{\{REPO_ROOT\}\}', $repoRootNorm
$patch = $content | ConvertFrom-Json

# policies объединяем по action+resource, чтобы не затереть чужие правила
$patchPolicies = @()
if ($patch.PSObject.Properties['policies']) {
    $patchPolicies = @($patch.policies)
    $patch.PSObject.Properties.Remove('policies')
}

$cfgPath = Join-Path $OpenCodeConfigDir "opencode.json"
if (Test-Path $cfgPath) {
    $bak = "$cfgPath.bak-$(Get-Date -Format yyyyMMdd-HHmmss)"
    Copy-Item $cfgPath $bak
    Write-Host "BACKUP: $bak" -ForegroundColor DarkGray

    # читаем и пишем строго как UTF-8: конфиг содержит кириллицу (пути в mcp)
    $base = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
    if (-not $SetDefaultModel -and $base.PSObject.Properties['model']) {
        # не навязываем модель по умолчанию, если она уже выбрана
        $patch.PSObject.Properties.Remove('model')
    }
    Merge-Json $base $patch
    # зарезервированные id провайдеров: блок `cloudflare` OpenCode игнорирует и
    # падает на своей авторизации — заменяется нашим `cf-workers` (см. docs/findings.md)
    foreach ($reserved in 'cloudflare') {
        if ($base.providers.PSObject.Properties[$reserved]) {
            $base.providers.PSObject.Properties.Remove($reserved)
            Write-Host "[WARN] провайдер '$reserved' удалён из конфига: id зарезервирован OpenCode, используй cf-workers" -ForegroundColor Yellow
        }
    }
    # провайдеры из шаблона управляются репозиторием: список моделей синхронизируем,
    # чтобы убранные из шаблона модели не оставались в панели
    foreach ($provId in @($patch.providers.PSObject.Properties.Name)) {
        if ($base.providers.PSObject.Properties[$provId]) {
            $base.providers.$provId | Add-Member -NotePropertyName 'models' `
                -NotePropertyValue $patch.providers.$provId.models -Force
        }
    }
    if ($patchPolicies.Count -gt 0) {
        $merged = @()
        if ($base.PSObject.Properties['policies']) { $merged = @($base.policies) }
        foreach ($p in $patchPolicies) {
            $dup = $merged | Where-Object { $_.action -eq $p.action -and $_.resource -eq $p.resource }
            if (-not $dup) { $merged = @($merged) + @($p) }
        }
        if ($base.PSObject.Properties['policies']) { $base.policies = $merged }
        else { $base | Add-Member -NotePropertyName 'policies' -NotePropertyValue $merged }
    }
    Write-TextNoBom $cfgPath ($base | ConvertTo-Json -Depth 20)
    Ok "opencode.json обновлён (провайдеры gemini-gw* добавлены, остальное сохранено)"
} else {
    Write-TextNoBom $cfgPath $content
    Ok "opencode.json создан"
}

if ($EnableFallback) {
    # Ветка opencode-v2 у пакета: 1.x собрана под V1 API плагинов и в V2 не грузится.
    $pluginId = "@azumag/opencode-rate-limit-fallback@$FallbackPluginVersion"
    $base = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8) | ConvertFrom-Json

    $existing = @()
    if ($base.PSObject.Properties['plugins']) { $existing = @($base.plugins) }
    $names = @($existing | ForEach-Object {
        if ($_ -is [string]) {
            $s = $_.Trim()
            $i = $s.LastIndexOf('@')
            if ($i -gt 0) { $s.Substring(0, $i) } else { $s }
        }
        elseif ($_.package) { $_.package }
        else { '' }
    })
    if ($names -notcontains '@azumag/opencode-rate-limit-fallback') {
        $existing = @($existing) + $pluginId
    }
    else {
        # пакет уже объявлен — заменяем запись, чтобы обновилась версия
        $existing = @($existing | ForEach-Object {
            $name = if ($_ -is [string]) {
                $s = $_.Trim(); $i = $s.LastIndexOf('@')
                if ($i -gt 0) { $s.Substring(0, $i) } else { $s }
            }
            elseif ($_.package) { $_.package }
            else { '' }
            if ($name -eq '@azumag/opencode-rate-limit-fallback') { $pluginId } else { $_ }
        })
    }
    if ($base.PSObject.Properties['plugins']) { $base.plugins = $existing }
    else { $base | Add-Member -NotePropertyName 'plugins' -NotePropertyValue $existing }
    Write-TextNoBom $cfgPath ($base | ConvertTo-Json -Depth 20)
    Ok "плагин fallback подключён: $pluginId"

    # цепочка: шаблон как основа, но настройки из существующего файла не теряем
    $fbPath = Join-Path $OpenCodeConfigDir "rate-limit-fallback.json"
    $fb = [IO.File]::ReadAllText((Join-Path $RepoRoot "templates\rate-limit-fallback.json.template"), [Text.Encoding]::UTF8) | ConvertFrom-Json
    $oldCooldown = $null
    if (Test-Path $fbPath) {
        try {
            $old = [IO.File]::ReadAllText($fbPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($old.PSObject.Properties['cooldownMs']) { $oldCooldown = [int]$old.cooldownMs }
        }
        catch { }
    }
    if ($CooldownMinutes -gt 0) {
        $cooldownMs = $CooldownMinutes * 60000
    }
    elseif ($null -ne $oldCooldown) {
        $cooldownMs = $oldCooldown
    }
    else {
        $cooldownMs = 15 * 60000
    }
    if ($fb.PSObject.Properties['cooldownMs']) { $fb.cooldownMs = $cooldownMs }
    else { $fb | Add-Member -NotePropertyName 'cooldownMs' -NotePropertyValue $cooldownMs }
    Write-TextNoBom $fbPath ($fb | ConvertTo-Json -Depth 10)
    Ok "rate-limit-fallback.json записан ($(@($fb.fallbackModels).Count) звеньев, cycle, cooldown $([math]::Round($cooldownMs/60000)) мин)"
}

# 4. Валидация JSON
[IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8) | ConvertFrom-Json | Out-Null
Ok "JSON валиден"

# 5. Проверка OpenCode CLI (не критично)
$oc = Get-Command opencode -ErrorAction SilentlyContinue
if (-not $oc) {
    $candidate = "$env:LOCALAPPDATA\Programs\ai.opencode.desktop\resources\opencode-cli.exe"
    if (Test-Path $candidate) { $oc = [pscustomobject]@{ Source = $candidate } }
}
if ($oc) { Ok "opencode найден: $($oc.Source)" }
else { Write-Host "WARN: opencode не найден. Установи OpenCode." -ForegroundColor Yellow }

Write-Host ""
Write-Host "Установка завершена. Дальше:" -ForegroundColor Cyan
Write-Host "  1. Проверь: powershell -ExecutionPolicy Bypass -File $RepoRoot\verify.ps1"
Write-Host "  2. Если включён fallback: powershell -ExecutionPolicy Bypass -File $RepoRoot\test-fallback.ps1"
Write-Host "  3. В OpenCode: /models -> Gemini Flash Lite (default / gw2 / gw3)."
Write-Host "     Перезапуск не нужен: конфиг подхватывается на лету."
