# Gemini в OpenCode через Cloudflare AI Gateway

## Что это

Обход геоблокировки Gemini API из РФ. Прямой `generativelanguage.googleapis.com`
и `*.workers.dev` заблокированы провайдером (DPI/SNI).

Схема: **OpenCode → Cloudflare AI Gateway (`/compat`) → Google AI Studio → ответ**.

Репозиторий хранит конфигурацию и скрипты проверки. Секреты (ключи Gemini,
токены шлюзов) лежат в `local/` и в git не попадают.

## Компоненты

- **AI Gateway:** account `43b8d91b89ed5dfb5f02f2777ddb1f59`, шлюзы `default`, `gw2`, `gw3`.
- **OpenCode V2:** провайдеры `gemini-gw`, `gemini-gw2`, `gemini-gw3`
  (`package: @opencode/ai/providers/openai-compatible`, endpoint `.../<gateway>/compat`).
- **Скрипты:** `install.ps1` (установка), `verify.ps1` (проверка),
  `quota-check.ps1` (статус моделей по шлюзам → `models-status.json`).
- **`worker.js` + `wrangler.toml`** — необязательный собственный прокси-воркер
  (если нужно ходить в Gemini вообще без AI Gateway).

## Ключи и индексы (критично)

В `Gemini.txt` валидные ключи лежат на строках **1, 10 и 19** (0-based).
Строки 0, 2–7, 9, 11–17, 20–25 — мусор/подписи, строки 8 и 17 пустые.

| Файл `local/` | Источник | Шлюз |
| :--- | :--- | :--- |
| `key1.txt` / `token1.txt` | строка 1 | `default` |
| `key2.txt` / `token2.txt` | строка 10 | `gw2` |
| `key3.txt` / `token3.txt` | строка 19 | `gw3` |

Соответствие не менять без перепроверки: `verify.ps1` пингует все три шлюза.

> Прежняя версия README и `quota-check.ps1` указывали строки 1/9/17 — это была
> ошибка (путаница 0-based и 1-based). Исправлено.

## Почему `{file:...}`, а не переменные окружения

OpenCode V2 подставляет содержимое файла в конфиг через `{file:путь}`.
Поэтому `GEMINI_API_KEY`, `CF_AIG_TOKEN*` в окружении **не нужны**, а
`install.ps1` их больше не создаёт. Файлы пишутся в **UTF-8 без BOM**: BOM
попал бы в значение ключа и дал бы 401.

## Установка

1. `git clone <repo> E:\github\gemini-proxy`
2. Скопировать `templates/secrets.example.txt` → `local/secrets.txt`, заполнить:
   - `KEY_1/2/3` — ключи из строк 1/10/19;
   - `TOKEN_DEFAULT/GW2/GW3` — токены аутентификации шлюзов из дашборда Cloudflare;
   - `ACCOUNT_ID` — ID аккаунта.
3. `powershell -ExecutionPolicy Bypass -File .\install.ps1`
   Конфиг `~/.config/opencode/opencode.json` **объединяется** с существующим:
   `mcp` и другие провайдеры сохраняются, старый файл копируется в `.bak-<дата>`.
   Модель по умолчанию не меняется, если она уже задана
   (принудительно — флаг `-SetDefaultModel`).
4. `powershell -ExecutionPolicy Bypass -File .\verify.ps1` → `RESULT: OK`.
5. В OpenCode: `/models` → группу `Gemini Flash Lite` (`default`, `gw2`, `gw3`).
   Перезапуск не нужен: конфиг подхватывается на лету.

## Модели

- `google-ai-studio/gemini-flash-lite-latest` — основная (~500 RPD на ключ).
- `google-ai-studio/gemini-3.5-flash-lite` — запасная.
- `google-ai-studio/gemini-3.5-flash` — только как последнее звено (~20 RPD).

Не использовать: `gemini-2.5-flash`, `gemini-2.5-pro` — отдают 404 для новых ключей.

## Fallback при 429

Плагин `@azumag/opencode-rate-limit-fallback` собран под V1 API плагинов
(`@opencode-ai/plugin@1.18.16`) и в OpenCode V2 может не загрузиться. По умолчанию
`install.ps1` его не ставит. Если нужен — `-EnableFallback` положит
`rate-limit-fallback.json`, но работоспособность надо проверить вручную.

Практичная замена: три провайдера в `/models` и переключение вручную при 429.

## Известные transient-проблемы

- `HTTP_503` — временная недоступность шлюза/апстрима, повторить позже.
- `HTTP_429` — дневная квота Free Tier исчерпана, сброс в полночь Pacific Time.
- `401 AiGatewayError` — неверный/протухший токен шлюза: пересоздать в дашборде
  (Settings → Create authentication token), затем снова `install.ps1`.

## Собственный воркер (необязательно)

`worker.js` — обратный прокси Gemini API для Cloudflare Workers:
`/v1beta/*` и OpenAI-совместимый `/v1beta/openai/chat/completions`, стриминг SSE.
Секреты — `wrangler secret put GEMINI_API_KEY` / `PROXY_TOKEN`.
Проверка: `node test-proxy.mjs https://gemini-proxy.<sub>.workers.dev <PROXY_TOKEN>`.

## Запреты

- Не коммитить `local/`, `Gemini.txt`, `secrets.txt`, `models-status.json`.
- Не пушить ключи и токены в git.
