#Requires -Version 5.1
<#
.SYNOPSIS
  Безопасно обновляет fallback-плагин: берёт версию из ветки opencode-v2,
  ставит её, прогоняет проверку и автотест, при провале откатывает конфиги.

.DESCRIPTION
  Версия 1.x пакета @azumag/opencode-rate-limit-fallback собрана под V1 API
  плагинов и в OpenCode V2 не загружается. Поэтому обновляться можно только
  по dist-tag `opencode-v2` — скрипт смотрит именно его и не даёт поставить
  `latest`.

  Порядок: сверка версий → бэкап конфигов → установка → test-fallback.ps1
  (заодно заставляет OpenCode скачать новую сборку) → verify.ps1 -SkipNetwork.
  Если любой шаг падает, оба конфига возвращаются к прежним.

.PARAMETER Force
  Переустановить, даже если версия уже совпадает.

.PARAMETER SkipTest
  Не запускать автотест (быстрее, но без проверки переключения).
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = $PSScriptRoot,
    [string]$OpenCodeConfigDir = "$env:USERPROFILE\.config\opencode",
    [switch]$Force,
    [switch]$SkipTest
)
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

$pkg = '@azumag/opencode-rate-limit-fallback'
$cfgPath = Join-Path $OpenCodeConfigDir "opencode.json"
$fbPath  = Join-Path $OpenCodeConfigDir "rate-limit-fallback.json"

function Fail($msg) { Write-Host "FAIL: $msg" -ForegroundColor Red; exit 1 }
function Ok($msg)   { Write-Host "OK:   $msg" -ForegroundColor Green }
function Info($msg) { Write-Host "      $msg" -ForegroundColor DarkGray }

if (-not (Test-Path $cfgPath)) { Fail "не найден $cfgPath (сначала install.ps1)" }

# 1. Что стоит сейчас
$cfg = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
$current = $null
foreach ($entry in @($cfg.plugins)) {
    $s = if ($entry -is [string]) { $entry } elseif ($entry.package) { $entry.package } else { '' }
    if ($s -like "$pkg@*") { $current = $s.Substring($pkg.Length + 1) }
    elseif ($s -eq $pkg) { $current = '(без версии)' }
}
Info "текущая версия: $(if ($current) { $current } else { 'плагин не подключён' })"

# 2. Какая версия в ветке opencode-v2
$meta = $null
try {
    $raw = curl.exe -sS --max-time 20 "https://registry.npmjs.org/$($pkg -replace '/', '%2F')" 2>$null
    $meta = $raw | ConvertFrom-Json
}
catch { }
if (-not $meta) { Fail "не удалось прочитать registry.npmjs.org" }

$target = $meta.'dist-tags'.'opencode-v2'
$latest = $meta.'dist-tags'.latest
if (-not $target) { Fail "у пакета нет dist-tag opencode-v2 — обновление остановлено" }
Info "opencode-v2: $target (latest: $latest — не использовать, это V1-ветка)"

if ($current -eq $target -and -not $Force) {
    Ok "уже актуально: $target"
    exit 0
}

# 3. Бэкап
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$cfgBak = "$cfgPath.upd-$stamp"
$fbBak  = "$fbPath.upd-$stamp"
Copy-Item $cfgPath $cfgBak -Force
if (Test-Path $fbPath) { Copy-Item $fbPath $fbBak -Force }
Info "бэкап: $cfgBak"

function Restore-Configs {
    Copy-Item $cfgBak $cfgPath -Force -ErrorAction SilentlyContinue
    if (Test-Path $fbBak) { Copy-Item $fbBak $fbPath -Force -ErrorAction SilentlyContinue }
    Write-Host "Конфиги откатаны к прежней версии." -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Установка $pkg@$target ..." -ForegroundColor Cyan
& powershell -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "install.ps1") `
    -OpenCodeConfigDir $OpenCodeConfigDir -EnableFallback -FallbackPluginVersion $target
if ($LASTEXITCODE -ne 0) { Restore-Configs; Fail "install.ps1 вернул $LASTEXITCODE" }

# 4. Запуск OpenCode скачивает сборку; заодно проверяем переключение при 429
if (-not $SkipTest) {
    Write-Host ""
    Write-Host "Автотест переключения при 429 ..." -ForegroundColor Cyan
    & powershell -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "test-fallback.ps1") -OpenCodeConfigDir $OpenCodeConfigDir
    if ($LASTEXITCODE -ne 0) { Restore-Configs; Fail "автотест не прошёл — новая версия не годится" }
}

Write-Host ""
Write-Host "Проверка конфигурации ..." -ForegroundColor Cyan
& powershell -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "verify.ps1") -OpenCodeConfigDir $OpenCodeConfigDir -SkipNetwork
if ($LASTEXITCODE -ne 0) { Restore-Configs; Fail "verify.ps1 вернул $LASTEXITCODE" }

Remove-Item $cfgBak, $fbBak -ErrorAction SilentlyContinue
Write-Host ""
$fromText = if ($current) { $current } else { 'не был подключён' }
Ok "обновлено: $fromText -> $target"
Write-Host "Если что-то пойдёт не так: npm view $pkg dist-tags, затем install.ps1 -EnableFallback -FallbackPluginVersion <версия>." -ForegroundColor DarkGray
