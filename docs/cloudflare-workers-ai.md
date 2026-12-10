# Cloudflare Workers AI в OpenCode

Справка по провайдеру `cloudflare`, который живёт рядом с Gemini в
`~/.config/opencode/opencode.json`. Данные проверены 09.12.2026 на этой машине
(запросы к API, каталог models.dev, документация Cloudflare).

## Что это и зачем

Cloudflare Workers AI — инференс моделей на edge-сети Cloudflare. Для нас это
**второй независимый канал** после Gemini через AI Gateway:

- доступен из РФ без VPN (`api.cloudflare.com` не заблокирован);
- бесплатный дневной лимит 10 000 нейронов;
- OpenAI-совместимый endpoint, поэтому в OpenCode работает обычный
  `@opencode/ai/providers/openai-compatible`.

## Конфигурация в OpenCode

```jsonc
"providers": {
  "cf-workers": {
    "name": "Cloudflare Workers AI",
    "package": "@opencode/ai/providers/openai-compatible",
    "settings": {
      "baseURL": "https://api.cloudflare.com/client/v4/accounts/<CF_ACCOUNT_ID>/ai/v1",
      "apiKey": "{file:E:/github/opencode-setup/local/cf-workers-ai-token.txt}"
    },
    "models": {
      "glm-4.7-flash":       { "name": "GLM 4.7 Flash (Cloudflare)", "modelID": "@cf/zai-org/glm-4.7-flash" },
      "llama-3.3-70b-fast":  { "name": "Llama 3.3 70B Fast (Cloudflare)", "modelID": "@cf/meta/llama-3.3-70b-instruct-fp8-fast" },
      "gpt-oss-120b":        { "name": "GPT OSS 120B (Cloudflare)", "modelID": "@cf/openai/gpt-oss-120b" },
      "gpt-oss-20b":         { "name": "GPT OSS 20B (Cloudflare)", "modelID": "@cf/openai/gpt-oss-20b" },
      "gemma-4-26b-a4b-it":  { "name": "Gemma 4 26B A4B IT (Cloudflare)", "modelID": "@cf/google/gemma-4-26b-a4b-it" }
    }
  }
}
```

Токен лежит в `local/cf-workers-ai-token.txt` (UTF-8 без BOM, в `.gitignore`) и
подставляется в `apiKey` через `{file:...}` — так же, как ключи Gemini. Токен
вида `cfut_…` берётся из переменной окружения `CLOUDFLARE_API_TOKEN` или из
`E:\github\secrets\ai.txt` (вне git). `install.ps1` записывает этот файл, если в
`local/secrets.txt` задано поле `CF_WORKERS_TOKEN`; без поля файл остаётся как
есть. В файл токен пишется без кавычек: если в `CLOUDFLARE_API_TOKEN` он сохранён
как `"cfut_…"`, обрежь кавычки по краям.

**id провайдера — `cf-workers`, не `cloudflare`.** `cloudflare` — встроенный
провайдер OpenCode: он перекрывает блок `providers.cloudflare`, игнорирует
`settings` и отвечает `Authentication error`, хотя токен рабочий. Проверено
09.12.2026 на OpenCode 2.4.6: с id `cf-workers` тот же конфиг отвечает `pong`.

**Важно: аккаунт Workers AI обычно другой, чем у AI Gateway.** У AI Gateway в
baseURL стоит аккаунт `43b8d9…`, а токен `cfut_…` выпущен в аккаунте
`914c78…` (проверено 10.12.2026: прежний `07277dbc…` отвечает `403`). Поэтому в
`local/secrets.txt` есть отдельное поле `CF_ACCOUNT_ID`
(если его нет — `install.ps1` подставит `ACCOUNT_ID`). Если перепутать аккаунты,
API отвечает `401 Authentication error`, хотя сам токен рабочий. Account ID — не
секрет: он есть в конфиге и в URL панели Cloudflare.

Вызов в OpenCode: `cf-workers/glm-4.7-flash` (префикс — id провайдера,
суффикс — ключ из `models`).

## Проверенный статус моделей

| Модель в OpenCode | ID у Cloudflare | Ответ | Tool calls |
| :--- | :--- | :--- | :--- |
| `glm-4.7-flash` | `@cf/zai-org/glm-4.7-flash` | 200 | да |
| `llama-3.3-70b-fast` | `@cf/meta/llama-3.3-70b-instruct-fp8-fast` | 200 | да |
| `gpt-oss-120b` | `@cf/openai/gpt-oss-120b` | 200 | да |
| `gpt-oss-20b` | `@cf/openai/gpt-oss-20b` | 200 | да |
| `gemma-4-26b-a4b-it` | `@cf/google/gemma-4-26b-a4b-it` | 200 | да |

Прогон через сам OpenCode: `opencode run -m cf-workers/glm-4.7-flash "Reply with the single word: pong"` → `Ping`.

Каталог аккаунта отдаёт 52 модели (`/client/v4/accounts/<id>/ai/models/search`),
но большинство — картинки, эмбеддинги, распознавание речи.

## План аккаунта и что из-за него недоступно

Аккаунт на **Workers Free**. Часть моделей требует Workers Paid или предоплаченных
кредитов AI Gateway — на них приходит `403`:

```
AiError: Model @cf/zai-org/glm-5.3 is not available on the Workers Free plan
```

Платными являются (по документации Cloudflare): `kimi-k2.6`, `kimi-k2.7-code`,
`glm-5.2`, `glm-5.3`, `glm-5.3-flash`, `deepseek-v4-flash-0731`,
`deepseek-v4.1-flash-1017`, `deepseek-v4-pro-0813`, `inkling-2-small`.
Проверено: `glm-5.3` и `deepseek-v4.1-flash-1017` действительно отдают 403.

## Квоты и лимиты

| Параметр | Значение |
| :--- | :--- |
| Бесплатно | 10 000 нейронов в сутки |
| Сброс | 00:00 UTC (= 03:00 МСК) |
| Сверх лимита на Free | запросы падают с ошибкой, доплаты нет |
| Workers Paid | 10 000 нейронов в сутки бесплатно, дальше $0.011 / 1000 нейронов |
| Rate limit (text generation) | 300 запросов в минуту |
| Платные модели | 20 запросов в минуту |

Нейрон — единица GPU-времени. В ответе API он приходит в `usage.neurons`,
так что расход видно по каждому запросу.

## Сколько реально стоит один запрос

Замеры на `glm-4.7-flash` (цена: 5 500 нейронов / M входных, 36 400 / M выходных):

| Запрос | Токены | Нейроны | Запросов на 10 000 |
| :--- | :--- | :--- | :--- |
| короткий | 62 + 100 | 3,98 | ~2 500 |
| средний | 1 212 + 300 | 17,59 | ~570 |
| gemma-4-26b, средний | 1 223 + 262 | 18,26 | ~550 |
| gpt-oss-20b, средний | 1 276 + 118 | 26,42 | ~380 |

В OpenCode контекст растёт с каждым шагом агента, поэтому практическая оценка —
**100–300 запросов в сутки** на free-плане, а не 2 500. Для сравнения: шесть
ключей Gemini дают около 3 000 запросов в сутки бесплатно.

Вывод по выбору модели:

- **`glm-4.7-flash`** — основная: самый дешёвый вход (5 500/M), поддерживает
  инструменты, контекст 131k.
- `gemma-4-26b-a4b-it` — альтернатива с большим контекстом (256k), вход дороже.
- `gpt-oss-20b` / `gpt-oss-120b` — дорогой вход (18 182/M и 31 818/M), брать
  только когда нужна их специфика.
- `llama-3.3-70b-fast` — контекст всего 24k, для агентских сессий тесно.

## Особенности, на которые натыкаешься

1. **Reasoning съедает `max_tokens`.** `glm-4.7-flash` и `gpt-oss-*` сначала
   пишут рассуждение в `message.reasoning`, и при маленьком `max_tokens`
   `content` приходит пустым (видели на 16 токенах). Для тестов давать хотя бы
   200–300.
2. **`finish_reason: "stop"` при пустом `content`** — не ошибка, а исчерпанный
   бюджет на рассуждение.
3. **Модели не пересекаются с Gemini по квоте** — это отдельный аккаунт, что и
   делает Cloudflare хорошим вторым эшелоном.
4. **Токен вида `cfut_...`** — это Workers AI API token, не глобальный
   Cloudflare API key. У него свои права.

## Проверка

```powershell
powershell -ExecutionPolicy Bypass -File .\check-cloudflare.ps1
```

Скрипт читает конфиг OpenCode, дёргает каждую настроенную модель, печатает
HTTP-код, ответ модели и число нейронов, отдельно показывает платные модели
(403 = нужен Workers Paid). Ключ в вывод не попадает.

## Как встроить в fallback

Сейчас цепочка fallback — только Gemini. Cloudflare можно добавить последним
звеном, чтобы при исчерпании всех ключей Gemini сессия уходила на Workers AI:

```json
{ "providerID": "cf-workers", "modelID": "glm-4.7-flash" }
```

Дописать в `~/.config/opencode/rate-limit-fallback.json` → `fallbackModels`,
затем `verify.ps1 -SkipNetwork`. Смысл: 10 000 нейронов в сутки — это ещё
несколько сотен запросов сверх лимитов Gemini.

## Кто ещё использует этот аккаунт

Квота нейронов общая на аккаунт Cloudflare, поэтому её расходуют не только
сессии OpenCode:

- `MAX\roles\blogger\tools\gptoss_news_post.py` — генерация постов `ainow`
  моделью `@cf/openai/gpt-oss-120b` (конфиг `ainow-boot-gptoss-automation.json`);
- `kalendar\docs\ai-orchestration` — маршрутизация моделей и промты.

При активной генерации постов вечером свободных нейронов для OpenCode остаётся
меньше: `check-cloudflare.ps1` покажет `429`, если дневной лимит уже выбран.

