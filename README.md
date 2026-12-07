# Gemini Proxy для OpenCode (через Cloudflare AI Gateway)

## Что это
Обход геоблокировки Gemini API из РФ через Cloudflare AI Gateway.
Прямой `generativelanguage.googleapis.com` и `*.workers.dev` заблокированы провайдером.

## Схема
OpenCode → AI Gateway (`gateway.ai.cloudflare.com`) → Google AI Studio → ответ.

## Ключевые компоненты
- **AI Gateway:** account `43b8d91b89ed5dfb5f02f2777ddb1f59`, шлюзы `default` (+ `gw2`, `gw3` при мульти-ключе).
- **OpenCode:** провайдер `gemini-gw` (и `gemini-gw2`, `gemini-gw3` при мульти-ключе), `baseURL` вида `.../google-ai-studio/v1beta`.
- **Fallback-плагин:** `@azumag/opencode-rate-limit-fallback@2.1.0`, конфиг `~/.config/opencode/rate-limit-fallback.json`.
- **Ключи:** `E:\github\Gemini.txt` (3 строки), токены шлюзов: `E:\github\gemini-proxy\local\cf-aig-token.txt` (default), `cf-aig-token-gw2.txt`, `cf-aig-token-gw3.txt`.
- **Скрипт проверки:** `quota-check.ps1` → `models-status.json`.

## Как восстановить, если сломалось
1. Запусти `quota-check.ps1` — проверь, какие модели живы.
2. Проверь `opencode.json` (валидный JSON, `headers.cf-aig-authorization`).
3. Проверь `rate-limit-fallback.json` (валидный JSON, модели существуют).
4. В новом терминале: `opencode run "тест"` без `--model` — должен ответить дефолт.
5. Если 401 — токен шлюза протух/неверный, пересоздай в дашборде.
6. Если 429 — дневная квота исчерпана, жди сброса (полночь PT) или переключайся на другой ключ/шлюз.

## Лимиты (Free Tier, эмпирически)
- `gemini-flash-lite-latest`: ~500 RPD
- `gemini-3.5-flash-lite`: ~500 RPD
- `gemini-3.5-flash`: ~20 RPD
Сброс — в полночь по Pacific Time.

## Запреты
- Не коммитить `local/` (токены) и `Gemini.txt`.
- Не пушить ключи в git.
