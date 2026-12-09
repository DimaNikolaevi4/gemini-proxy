#Requires -Version 5.1
<#
.SYNOPSIS
  Проверяет, что fallback-плагин действительно переключает модель при HTTP 429.

.DESCRIPTION
  Поднимает локальный mock-провайдер, который на POST отвечает 429, временно
  добавляет его первым звеном цепочки и запускает `opencode run --standalone`
  на его модели. Если плагин работает, OpenCode переключится на следующую
  модель цепочки (gemini-gw) и ответит.

  Конфиги (~/.config/opencode/opencode.json и rate-limit-fallback.json)
  восстанавливаются в исходное состояние в любом случае.

  Тест сетевой: расходуется один реальный запрос к Gemini.

.PARAMETER Port
  Порт mock-провайдера. Если занят, берётся следующий свободный.
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = $PSScriptRoot,
    [string]$OpenCodeConfigDir = "$env:USERPROFILE\.config\opencode",
    [int]$Port = 18080,
    [string]$Prompt = "Reply with the single word: pong",
    [int]$TimeoutSec = 240
)
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

$cfgPath = Join-Path $OpenCodeConfigDir "opencode.json"
$fbPath  = Join-Path $OpenCodeConfigDir "rate-limit-fallback.json"
foreach ($p in @($cfgPath, $fbPath)) {
    if (-not (Test-Path $p)) { Write-Host "FAIL: не найден $p (сначала install.ps1 -EnableFallback)" -ForegroundColor Red; exit 1 }
}

# OpenCode CLI
$cli = $null
$onPath = Get-Command opencode -ErrorAction SilentlyContinue
if ($onPath) { $cli = $onPath.Source }
else {
    $candidate = "$env:LOCALAPPDATA\Programs\ai.opencode.desktop\resources\opencode-cli.exe"
    if (Test-Path $candidate) { $cli = $candidate }
}
if (-not $cli) { Write-Host "FAIL: opencode не найден" -ForegroundColor Red; exit 1 }

function Find-FreePort($start, $count = 10) {
    for ($p = $start; $p -lt $start + $count; $p++) {
        $probe = $null
        try {
            $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $p)
            $probe.Start(); $probe.Stop(); return $p
        }
        catch { if ($probe) { try { $probe.Stop() } catch {} } }
    }
    return $null
}
$Port = Find-FreePort $Port
if (-not $Port) { Write-Host "FAIL: нет свободного порта" -ForegroundColor Red; exit 1 }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$cfgBackup = Join-Path $env:TEMP "opencode.json.fbtest-$stamp"
$fbBackup  = Join-Path $env:TEMP "rate-limit-fallback.json.fbtest-$stamp"
Copy-Item $cfgPath $cfgBackup -Force
Copy-Item $fbPath $fbBackup -Force

$logPath = Join-Path $env:TEMP "fallback-mock-$stamp.log"
$outPath = Join-Path $env:TEMP "fallback-out-$stamp.txt"
$job = $null

$mockScript = {
    param($port, $logPath)
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://localhost:$port/")
    $listener.Start()
    Add-Content -Path $logPath -Value "listening"
    while ($true) {
        try { $ctx = $listener.GetContext() } catch { break }
        $path = $ctx.Request.Url.AbsolutePath
        Add-Content -Path $logPath -Value "$($ctx.Request.HttpMethod) $path"
        if ($ctx.Request.HttpMethod -eq 'GET') {
            $body = '{"object":"list","data":[{"id":"fake-model","object":"model","created":0,"owned_by":"mock"}]}'
            $code = 200
        }
        else {
            $body = '{"error":{"message":"Rate limit exceeded for mock provider. Please try again later.","type":"rate_limit_error","code":"rate_limit_exceeded"}}'
            $code = 429
        }
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($body)
            $ctx.Response.StatusCode = $code
            $ctx.Response.ContentType = 'application/json'
            $ctx.Response.ContentLength64 = $bytes.Length
            $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
            $ctx.Response.Close()
        }
        catch { }
    }
}

try {
    # 1. Временный mock-провайдер + первое звено цепочки
    $cfg = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $mock = [pscustomobject]@{
        name     = 'Mock 429 (fallback test)'
        package  = '@opencode/ai/providers/openai-compatible'
        settings = [pscustomobject]@{ baseURL = "http://localhost:$Port/v1"; apiKey = 'mock-key' }
        models   = [pscustomobject]@{ 'fake-model' = [pscustomobject]@{ name = 'Mock 429' } }
    }
    if ($cfg.providers.PSObject.Properties['mock429']) { $cfg.providers.mock429 = $mock }
    else { $cfg.providers | Add-Member -NotePropertyName 'mock429' -NotePropertyValue $mock }
    [IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 20), $Utf8NoBom)

    $fb = [IO.File]::ReadAllText($fbPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $fb.fallbackModels = @([pscustomobject]@{ providerID = 'mock429'; modelID = 'fake-model' }) + @($fb.fallbackModels)
    [IO.File]::WriteAllText($fbPath, ($fb | ConvertTo-Json -Depth 10), $Utf8NoBom)

    # 2. Mock-сервер
    $job = Start-Job -ScriptBlock $mockScript -ArgumentList $Port, $logPath
    $ready = $false
    for ($i = 0; $i -lt 50; $i++) {
        Start-Sleep -Milliseconds 200
        try {
            $probe = New-Object System.Net.Sockets.TcpClient
            $probe.Connect('127.0.0.1', $Port); $probe.Close(); $ready = $true; break
        }
        catch { }
    }
    if (-not $ready) { throw "mock-сервер не поднялся на порту $Port" }

    # 3. Прогон OpenCode на модели mock-провайдера
    Write-Host "Запуск opencode run --standalone -m mock429/fake-model ..." -ForegroundColor DarkGray
    $env:OPENCODE_LOG_LEVEL = 'INFO'
    $argLine = "run --standalone -m mock429/fake-model `"$Prompt`""
    $proc = Start-Process -FilePath $cli -ArgumentList $argLine -NoNewWindow -PassThru -Wait `
        -RedirectStandardOutput $outPath -RedirectStandardError "$outPath.err"
    $code = $proc.ExitCode
    if ((Test-Path "$outPath.err") -and (Get-Item "$outPath.err").Length -gt 0) {
        # stderr OpenCode (прогресс/ретраи) дописываем в общий вывод
        Add-Content -Path $outPath -Value ([IO.File]::ReadAllText("$outPath.err", [Text.Encoding]::UTF8))
    }
    $text = if (Test-Path $outPath) { [IO.File]::ReadAllText($outPath) } else { '' }
    $plain = $text -replace "`e\[[0-9;]*m", ''

    $requests = @(Get-Content $logPath -ErrorAction SilentlyContinue | Where-Object { $_ -match '^POST ' }).Count
    $answered = $plain -match '(?i)\bpong\b'

    Write-Host ""
    Write-Host "mock 429 запросов: $requests" -ForegroundColor DarkGray
    Write-Host "exit code: $code" -ForegroundColor DarkGray
    Write-Host "ответ содержит 'pong': $answered" -ForegroundColor DarkGray

    $failed = 0
    function Check($name, $ok, $detail = "") {
        if ($ok) { Write-Host "[PASS] $name $detail" -ForegroundColor Green }
        else     { Write-Host "[FAIL] $name $detail" -ForegroundColor Red; $script:failed++ }
    }
    Check "OpenCode завершился успешно" ($code -eq 0) "(exit=$code)"
    Check "ошибка 429 получена" ($requests -ge 1) "(requests=$requests)"
    Check "был повтор после 429" ($requests -ge 2) "(requests=$requests)"
    Check "ответ получен с другой модели" $answered

    Write-Host ""
    if ($failed -eq 0) { Write-Host "RESULT: OK (fallback работает)" -ForegroundColor Green; exit 0 }
    else { Write-Host "RESULT: FAIL ($failed)" -ForegroundColor Red; Write-Host "вывод: $outPath" -ForegroundColor DarkGray; exit 1 }
}
catch {
    Write-Host "FAIL: $($_.Exception.GetType().Name): $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    if ($job) { Stop-Job $job -ErrorAction SilentlyContinue; Remove-Job $job -Force -ErrorAction SilentlyContinue }
    Copy-Item $cfgBackup $cfgPath -Force -ErrorAction SilentlyContinue
    Copy-Item $fbBackup $fbPath -Force -ErrorAction SilentlyContinue
    Remove-Item $cfgBackup, $fbBackup -ErrorAction SilentlyContinue
    Write-Host "Конфиги восстановлены." -ForegroundColor DarkGray
}
