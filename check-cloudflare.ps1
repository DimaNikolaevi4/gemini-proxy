#Requires -Version 5.1
<#
.SYNOPSIS
  Проверяет Cloudflare Workers AI: модели из конфига OpenCode, план аккаунта, расход нейронов.

.DESCRIPTION
  Читает провайдер `cloudflare` из ~/.config/opencode/opencode.json, дёргает
  каждую объявленную модель коротким запросом и печатает HTTP-код, ответ и
  количество нейронов. Отдельно проверяет модели, которые требуют Workers Paid
  (403 = платная модель на free-плане).

  Ключ нигде не выводится. Код выхода 1, если ни одна модель не ответила.
#>
[CmdletBinding()]
param(
    [string]$OpenCodeConfigDir = "$env:USERPROFILE\.config\opencode",
    [string]$ProviderId = "cloudflare",
    [int]$MaxTokens = 200
)
$ErrorActionPreference = "Stop"

$cfgPath = Join-Path $OpenCodeConfigDir "opencode.json"
if (-not (Test-Path $cfgPath)) { Write-Host "FAIL: не найден $cfgPath" -ForegroundColor Red; exit 1 }

$cfg = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
$prov = $cfg.providers.$ProviderId
if (-not $prov) { Write-Host "FAIL: провайдер '$ProviderId' не найден в конфиге" -ForegroundColor Red; exit 1 }

$base = $prov.settings.baseURL
$key = $prov.settings.apiKey
if (-not $base -or -not $key) { Write-Host "FAIL: нет baseURL или apiKey у провайдера" -ForegroundColor Red; exit 1 }
if ($base -match '\{file:([^}]+)\}') {
    $file = $matches[1]
    if (Test-Path $file) { $key = ([IO.File]::ReadAllText($file)).Trim() }
    else { Write-Host "FAIL: не найден файл с ключом $file" -ForegroundColor Red; exit 1 }
}

$bodyFile = Join-Path $env:TEMP "cf-check-$([Guid]::NewGuid().ToString('N')).json"
$rows = @()

function Invoke-Chat($modelId, $prompt) {
    $payload = @{
        model    = $modelId
        messages = @(@{ role = 'user'; content = $prompt })
        max_tokens = $MaxTokens
    } | ConvertTo-Json -Depth 6 -Compress
    [IO.File]::WriteAllText($bodyFile, $payload, (New-Object System.Text.UTF8Encoding $false))
    $raw = curl.exe -sS --max-time 90 -w "`nHTTPCODE:%{http_code}" "$base/chat/completions" `
        -H "Content-Type: application/json" `
        -H "Authorization: Bearer $key" `
        --data-binary "@$bodyFile" 2>&1 | Out-String
    $code = if ($raw -match 'HTTPCODE:(\d+)') { $matches[1] } else { '000' }
    $json = $raw -replace '\s*HTTPCODE:\d+\s*$', ''
    return @{ code = $code; json = $json }
}

Write-Host "Cloudflare Workers AI: $($prov.name)" -ForegroundColor Cyan
Write-Host "endpoint: $($base -replace '/accounts/[^/]+/', '/accounts/<id>/')" -ForegroundColor DarkGray
Write-Host ""

foreach ($m in $prov.models.PSObject.Properties) {
    $modelId = if ($m.Value.modelID) { $m.Value.modelID } else { $m.Name }
    $r = Invoke-Chat $modelId 'Reply with the single word: pong'

    $status = 'OK'
    $detail = ''
    if ($r.code -eq '200') {
        try {
            $j = $r.json | ConvertFrom-Json
            $content = [string]$j.choices[0].message.content
            $neurons = $j.usage.neurons
            if (-not $content) { $content = '(пусто: reasoning съел max_tokens)' }
            $detail = "content='$content' neurons=$(if ($neurons) { [math]::Round([double]$neurons,2) } else { '?' })"
        }
        catch { $detail = 'не разобрал JSON' }
    }
    elseif ($r.code -eq '403') {
        $status = 'PAID_PLAN'
        $detail = 'модель требует Workers Paid'
    }
    elseif ($r.code -eq '429') {
        $status = 'RATE_LIMIT'
        $detail = 'лимит запросов'
    }
    else {
        $status = "HTTP_$($r.code)"
        $detail = ($r.json -replace '\s+', ' ').Substring(0, [Math]::Min(140, ($r.json -replace '\s+', ' ').Length))
    }
    $rows += [pscustomobject]@{
        model  = $m.Name
        id     = $modelId
        http   = $r.code
        status = $status
        detail = $detail
    }
}

Remove-Item $bodyFile -ErrorAction SilentlyContinue
$rows | Format-Table -AutoSize -Wrap

$ok = @($rows | Where-Object { $_.status -eq 'OK' }).Count
Write-Host ""
Write-Host "Рабочих моделей: $ok из $($rows.Count)" -ForegroundColor $(if ($ok -gt 0) { 'Green' } else { 'Red' })
Write-Host "Бесплатный лимит: 10 000 нейронов в сутки, сброс 00:00 UTC." -ForegroundColor DarkGray
Write-Host "Платные модели (403) не считаются ошибкой конфигурации — нужен Workers Paid." -ForegroundColor DarkGray

if ($ok -eq 0) { exit 1 }
