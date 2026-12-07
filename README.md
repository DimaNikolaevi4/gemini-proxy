# Gemini Proxy для OpenCode (через Cloudflare AI Gateway)

## Что это
Обход геоблокировки Gemini API из РФ через Cloudflare AI Gateway.
Прямой `generativelanguage.googleapis.com` и `*.workers.dev` заблокированы провайдером (DPI/SNI).

## Схема
OpenCode → AI Gateway (`gateway.ai.cloudflare.com`) → Google AI Studio → ответ.

## Ключевые компоненты
- **AI Gateway:** account `43b8d91b89ed5dfb5f02f2777ddb1f59`, шлюзы `default`, `gw2`, `gw3`.
- **OpenCode:** провайдеры `gemini-gw`, `gemini-gw2`, `gemini-gw3` (OpenAI-совместимый endpoint `/compat`), модель по умолчанию `gemini-gw/google-ai-studio/gemini-flash-lite-latest`.
- **Fallback-плагин:** `@azumag/opencode-rate-limit-fallback@2.1.0`, конфиг `~/.config/opencode/rate-limit-fallback.json` (9 звеньев, cycle).
- **Скрипт проверки:** `quota-check.ps1` → `models-status.json`.
- **Шаблоны и установка:** `templates/`, `install.ps1`, `verify.ps1`.

## Ключи и их индексы (критично)
- Валидные ключи в `Gemini.txt` — на строках **1, 9, 17** (0-based). Строки 0 и 2 невалидны (`API_KEY_INVALID`).
- Соответствие:
  - `GEMINI_API_KEY` ← строка 1 (шлюз `default`)
  - `GEMINI_API_KEY_2` ← строка 9 (шлюз `gw2`)
  - `GEMINI_API_KEY_3` ← строка 17 (шлюз `gw3`)
- Не менять это соответствие без перепроверки каждого ключа через `quota-check.ps1`.

## Токены шлюзов
- `local/cf-aig-token.txt` ← шлюз `default` → переменная `CF_AIG_TOKEN`
- `local/cf-aig-token-gw2.txt` ← шлюз `gw2` → переменная `CF_AIG_TOKEN_GW2`
- `local/cf-aig-token-gw3.txt` ← шлюз `gw3` → переменная `CF_AIG_TOKEN_GW3`

## Модели в конфиге (актуальный минимум)
- `google-ai-studio/gemini-flash-lite-latest` (~500 RPD на ключ) — основная.
- `google-ai-studio/gemini-3.5-flash-lite` (~500 RPD на ключ) — fallback.
- `google-ai-studio/gemini-3.5-flash` (~20 RPD на ключ, только как последнее звено).

Не использовать:
- `gemini-2.5-flash` и `gemini-2.5-pro` — отдают 404 для новых ключей.

## Известные transient-проблемы
- `HTTP_503` от AI Gateway/апстрима — временная недоступность, не ошибка конфига. Проверять повторным запуском `quota-check.ps1` позже.
- `HTTP_429` — дневная квота Free Tier исчерпана. Сброс в полночь Pacific Time.
- `401 AiGatewayError` — неверный/протухший токен шлюза; пересоздать в дашборде (Settings → Create authentication token).

## Восстановление (быстро)
1. Запусти `powershell -ExecutionPolicy Bypass -File E:\github\gemini-proxy\quota-check.ps1` — проверь, какие модели живы.
2. Проверь `~/.config/opencode/opencode.json` (валидный JSON, провайдеры/headers).
3. Проверь `~/.config/opencode/rate-limit-fallback.json`.
4. В новом терминале: `opencode run "тест"` без `--model`.

Подробная инструкция для новой машины — в разделе «Восстановление на новой машине».

## Восстановление на новой машине

Требуется: Windows, PowerShell 5.1+, установленный OpenCode, аккаунт Cloudflare с тремя шлюзами (`default`, `gw2`, `gw3`).

1. `git clone <repo> E:\github\gemini-proxy`
2. Скопируй `templates/secrets.example.txt` → `local/secrets.txt`, заполни реальными значениями:
   - `KEY_1/2/3` — три валидных Gemini API key (разные проекты). Соответствие по умолчанию: KEY_1=строка 1, KEY_2=строка 9, KEY_3=строка 17 из `Gemini.txt`.
   - `TOKEN_DEFAULT/GW2/GW3` — токены аутентификации AI Gateway (создаются в дашборде для каждого шлюза).
   - `ACCOUNT_ID` — ID аккаунта Cloudflare.
3. Положи `Gemini.txt` (или пропусти — `install.ps1` берёт ключи из `secrets.txt`).
4. Запусти: `powershell -ExecutionPolicy Bypass -File E:\github\gemini-proxy\install.ps1`
5. **Закрой и открой новый терминал** (чтобы подхватились User env vars).
6. Запусти: `powershell -ExecutionPolicy Bypass -File E:\github\gemini-proxy\verify.ps1` — должен быть `RESULT: OK`.
7. Запусти: `powershell -ExecutionPolicy Bypass -File E:\github\gemini-proxy\quota-check.ps1` — должен показать статусы моделей по трём провайдерам.

Если на шаге 6 падает `gateway ping` с 401 — пересоздай токены в дашборде (Settings → Create authentication token).
Если 404 — модель недоступна для ключа, замени `gemini-flash-lite-latest` на актуальную из `quota-check.ps1`.

## Запреты
- Не коммитить `local/` (токены), `Gemini.txt`, `secrets.txt`, `models-status.json`.
- Не пушить ключи в git.
