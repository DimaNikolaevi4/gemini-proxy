# Gemini в OpenCode через Cloudflare AI Gateway

## Что это и зачем

Обход геоблокировки Gemini API из РФ. Прямой `generativelanguage.googleapis.com`
и `*.workers.dev` заблокированы провайдером (DPI/SNI): запрос либо не проходит,
либо Google отвечает «User location is not supported».

Схема: **OpenCode → Cloudflare AI Gateway (`/compat`) → Google AI Studio → ответ**.

Репозиторий хранит конфигурацию и скрипты проверки. Секреты (ключи Gemini,
токены шлюзов) лежат в `local/` и в git не попадают.

## Компоненты

- **AI Gateway:** аккаунт Cloudflare `43b8d91b89ed5dfb5f02f2777ddb1f59`, шлюзы
  `default`, `gw2`, `gw3` (три шлюза = три независимые квоты).
- **OpenCode V2:** провайдеры `gemini-gw`, `gemini-gw2`, `gemini-gw3`
  (`package: @opencode/ai/providers/openai-compatible`, endpoint `.../<gateway>/compat`).
- **Скрипты:** `install.ps1` (установка), `verify.ps1` (проверка),
  `test-fallback.ps1` (автотест переключения при 429),
  `update-plugin.ps1` (безопасное обновление плагина),
  `quota-check.ps1` (статус моделей по шлюзам → `models-status.json`).
- **Fallback при 429:** `@azumag/opencode-rate-limit-fallback@2.1.1`
  (V2-сборка) + `rate-limit-fallback.json`, включается `install.ps1 -EnableFallback`.
- **`worker/`** — необязательный собственный прокси-воркер (если нужно ходить
  в Gemini вообще без AI Gateway).

## Ключи и индексы (критично)

Ключи Gemini лежат в файле секретов `E:\github\secrets\gemini.txt`.
Валидные ключи — на строках **1, 10 и 19** (0-based). Строки 0, 2–7, 9, 11–17,
20–25 — подписи и пустые строки.

| Файл `local/` | Источник | Шлюз |
| :--- | :--- | :--- |
| `key1.txt` / `token1.txt` | строка 1 | `default` |
| `key2.txt` / `token2.txt` | строка 10 | `gw2` |
| `key3.txt` / `token3.txt` | строка 19 | `gw3` |

Соответствие не менять без перепроверки: `verify.ps1` пингует все три шлюза.

> Прежняя версия README и `quota-check.ps1` указывали строки 1/9/17 — это была
> ошибка (путаница 0-based и 1-based). Исправлено; строки перепроверены 09.12.2026.

## Почему `{file:...}`, а не переменные окружения

OpenCode V2 подставляет содержимое файла в конфиг через `{file:путь}`.
Поэтому `GEMINI_API_KEY`, `CF_AIG_TOKEN*` в окружении **не нужны**, а
`install.ps1` их больше не создаёт. Файлы пишутся в **UTF-8 без BOM**: BOM
попал бы в значение ключа и дал бы 401.

## Установка

1. `git clone https://github.com/DimaNikolaevi4/opencode-setup.git E:\github\opencode-setup`
2. Скопировать `templates/secrets.example.txt` → `local/secrets.txt`, заполнить:
   - `KEY_1/2/3` — ключи из строк 1/10/19 файла `E:\github\secrets\gemini.txt`;
   - `TOKEN_DEFAULT/GW2/GW3` — токены аутентификации шлюзов из дашборда Cloudflare;
   - `ACCOUNT_ID` — ID аккаунта.
3. `powershell -ExecutionPolicy Bypass -File .\install.ps1`
   Конфиг `~/.config/opencode/opencode.json` **объединяется** с существующим:
   `mcp` и другие провайдеры сохраняются, старый файл копируется в `.bak-<дата>`.
   Модель по умолчанию не меняется, если она уже задана
   (принудительно — флаг `-SetDefaultModel`).
4. `powershell -ExecutionPolicy Bypass -File .\verify.ps1` → `RESULT: OK`.
5. Fallback (необязательно): `.\install.ps1 -EnableFallback` — подключает плагин
   и цепочку `gemini-gw → gw2 → gw3`. Версия плагина —
   `-FallbackPluginVersion` (по умолчанию `2.1.1`, сборка `opencode-v2`),
   пауза после исчерпания цепочки — `-CooldownMinutes` (по умолчанию 15).
6. `powershell -ExecutionPolicy Bypass -File .\test-fallback.ps1` — автотест
   переключения: поднимает mock-провайдер с 429 и проверяет, что ответ пришёл
   уже с Gemini. Конфиги восстанавливает сам.
7. В OpenCode: `/models` → выбрать `Flash Lite — ключ 1 (основная)`.
   Остальные модели — резерв для автоматики, вручную их выбирать не нужно.
   Перезапуск не нужен: конфиг подхватывается на лету.

Проверка без расхода квоты: `.\verify.ps1 -SkipNetwork` — только конфиг и файлы.

## Модели и панель выбора

В панели `/models` видно шесть наших моделей — это **одни и те же три модели
на трёх разных ключах**. Работать нужно с первой:

| Название в панели | Модель | Квота |
| :--- | :--- | :--- |
| **Flash Lite — ключ 1 (основная)** | `gemini-flash-lite-latest` | ~500 RPD, ключ 1 |
| Flash Lite — ключ 2 (резерв) | `gemini-flash-lite-latest` | ~500 RPD, ключ 2 |
| Flash Lite — ключ 3 (резерв) | `gemini-flash-lite-latest` | ~500 RPD, ключ 3 |
| 3.5 Flash Lite — ключ 1 (запас) | `gemini-3.5-flash-lite` | ~500 RPD, ключ 1 |
| 3.5 Flash Lite — ключ 2 (запас) | `gemini-3.5-flash-lite` | ~500 RPD, ключ 2 |
| 3.5 Flash Lite — ключ 3 (запас) | `gemini-3.5-flash-lite` | ~500 RPD, ключ 3 |

Резервные нужны только для автоматического переключения при 429 — выбирать их
вручную смысла нет. Суммарно шесть звеньев дают около 3000 запросов в сутки.

Встроенный провайдер `google` (десяток моделей вида `google/gemini-…`) в панели
**отключён**: он требует ключа Google и всё равно заблокирован из РФ по SNI,
поэтому только путал список. Отключение — правило в `opencode.json`:

```json
"policies": [{ "action": "provider.use", "resource": "google", "effect": "deny" }]
```

Убрана и `gemini-3.5-flash` (~20 RPD на ключ): как автоматическое звено она
почти ничего не даёт, а место в списке и проход в цепочке занимала.

Чтобы оставить в панели совсем минимум, удалите из
`templates/opencode.json.template` модели `gemini-3.5-flash-lite` и
соответствующие звенья из `templates/rate-limit-fallback.json.template`,
затем прогоните `install.ps1 -EnableFallback` — скрипт синхронизирует список
моделей провайдеров `gemini-gw*` строго с шаблоном (лишние модели удаляются).

Не использовать: `gemini-2.5-flash`, `gemini-2.5-pro` — отдают 404 для новых ключей.

## Fallback при 429

Плагин `@azumag/opencode-rate-limit-fallback` подключён в V2-сборке
(`@2.1.1`, dist-tag `opencode-v2`) — версия 1.x собиралась под V1 API плагинов
и в OpenCode V2 не загружается.

Установка: `install.ps1 -EnableFallback`. Что делает:

- добавляет в `opencode.json` → `plugins: ["@azumag/opencode-rate-limit-fallback@2.1.1"]`;
- кладёт `~/.config/opencode/rate-limit-fallback.json` с цепочкой
  `gemini-gw → gemini-gw2 → gemini-gw3` на `flash-lite`, затем то же
  на `3.5-flash-lite` (6 звеньев).

Логика: при ошибке 429/quota плагин переключает модель сессии на следующее
звено, повторяет запрос через 1 секунду и возвращает исходную модель, когда
приходит новый пользовательский промпт. Настройки: `fallbackMode` (`cycle`),
`cooldownMs`, `otherModels` (`ignore` — не трогать модели вне цепочки).

### Пауза после исчерпания цепочки

`cooldownMs` — **15 минут** (по умолчанию с 09.12.2026; флаг `-CooldownMinutes`).
Плагин удваивает паузу при каждом новом исчерпании: 15 → 30 → 60 мин, дальше
потолок 1 час. Раньше стоял час сразу, то есть после первого исчерпания сессия
простаивала час.

Изменение `cooldownMs` действует без переустановки: `install.ps1 -EnableFallback
-CooldownMinutes 5`. Существующее значение сохраняется, если флаг не указан.

### Сколько стоит перебор цепочки

Каждое звено — один запрос. 429 квоту не списывает (Google отклоняет запрос),
так что перебор не «сжигает» лимит, а только тратит время: до 6 отклонённых
запросов за проход. При исчерпанной дневной квоте повтор раз в 15 минут даёт
до ~35 проходов в сутки — это отклонения, а не расход.

Если это мешает, цепочку можно сократить: оставить только `flash-lite` по трём
шлюзам, убрав `3.5-flash-lite` из `templates/rate-limit-fallback.json.template`
и из `templates/opencode.json.template`, затем `install.ps1 -EnableFallback`.

Проверено 09.12.2026: mock-провайдер отдавал 429, OpenCode показал
`retrying (attempt 2)`, сессия переключилась на `gemini-gw` и ответила.

Повторить проверку в любой момент: `.\test-fallback.ps1` (mock на
`localhost`, `opencode run --standalone`, конфиги восстанавливаются в `finally`).
Скрипт печатает число запросов к mock, код выхода и признак ответа.

### Обновление плагина

`.\update-plugin.ps1` — один шаг, всё под контролем:

1. читает `dist-tags` пакета и берёт версию **только** из `opencode-v2`;
2. если она уже стоит — выходит с «уже актуально» (`-Force` — переустановить);
3. делает бэкап конфигов, ставит версию через `install.ps1`;
4. прогоняет `test-fallback.ps1` (заодно OpenCode скачивает новую сборку) и
   `verify.ps1 -SkipNetwork`;
5. при провале любого шага возвращает оба конфига к прежним.

`latest` (1.70.11) — V1-ветка, скрипт её не использует. Быстрый вариант без
автотеста: `.\update-plugin.ps1 -SkipTest`.
Проверено 09.12.2026: откат при сломанном шаблоне вернул конфиги байт в байт.

## Нативный канал Gemini: подписи мыслей (thought_signature)

Gemini 3 требует, чтобы у каждого вызова инструмента в отправляемой истории был
`thoughtSignature`. Через OpenAI-совместимый эндпоинт подпись приходит в
`tool_calls[].extra_content.google.thought_signature`. Если её нет, Google
отвечает `400 INVALID_ARGUMENT`:

```
Function call is missing a thought_signature in functionCall parts... Additional
data, function call `default_api:shell` , position 2.
```

Проверено 09.12.2026 на OpenCode 2.4.6: в чистой сессии Gemini подписи
сохраняются (в том числе через `gemini-gw*`), ошибка появляется, когда в истории
уже есть вызовы инструментов от другой модели — например, переключили модель
посреди сессии или сессия начиналась на DeepSeek/Cloudflare. Позиция в ошибке —
номер такой части в запросе.

Что делать:

1. **Не смешивать модели в одной сессии с инструментами.** Перед переходом на
   Gemini начинать новую сессию.
2. Fallback-цепочку держать внутри Gemini (`gemini-gw` → `gm2` → `gw3`): после
   переключения на другой провайдер история потеряет подписи.
3. Для Gemini есть нативный канал без OpenAI-трансляции — провайдер
   `gemini-native` (`package: @opencode/ai/providers/google`, baseURL
   `.../google-ai-studio/v1beta` через тот же AI Gateway). Он ходит в
   `generateContent`/`streamGenerateContent` напрямую, как Google SDK, и
   проверен на цепочке из двух вызовов `shell`.

```jsonc
"gemini-native": {
  "package": "@opencode/ai/providers/google",
  "settings": {
    "baseURL": "https://gateway.ai.cloudflare.com/v1/<ACCOUNT_ID>/default/google-ai-studio/v1beta",
    "apiKey": "{file:.../local/key1.txt}"
  },
  "headers": { "cf-aig-authorization": "Bearer {file:.../local/token1.txt}" },
  "models": { "gemini-flash-lite-latest": {}, "gemini-3.5-flash-lite": {} }
}
```

Квота та же (ключ `key1`), но канал не зависит от корректности compat-слоя.
`gemini-2.5-*` на этом шлюзе отдают 404 — использовать `gemini-3.5-flash-lite`
или `gemini-flash-lite-latest`.

## Собственный воркер (необязательно)

`worker/worker.js` — обратный прокси Gemini API для Cloudflare Workers:
`/v1beta/*` и OpenAI-совместимый `/v1beta/openai/chat/completions`, стриминг SSE.
Секреты — `wrangler secret put GEMINI_API_KEY` / `PROXY_TOKEN`.
Развёртывание: `cd worker; npx wrangler deploy`.
Проверка: `node worker/test-proxy.mjs https://gemini-proxy.<sub>.workers.dev <PROXY_TOKEN>`.

## Запреты

- Не коммитить `local/`, `secrets.txt`, `models-status.json`, `*.bak-*`.
- Не пушить ключи и токены в git.
