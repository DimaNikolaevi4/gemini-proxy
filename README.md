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
  `test-fallback.ps1` (автотест переключения при 429),
  `update-plugin.ps1` (безопасное обновление плагина),
  `check-cloudflare.ps1` (проверка Workers AI),
  `quota-check.ps1` (статус моделей по шлюзам → `models-status.json`).
- **Cloudflare Workers AI** — второй провайдер, справка в
  `docs/cloudflare-workers-ai.md`.
- **Fallback при 429:** `@azumag/opencode-rate-limit-fallback@2.1.1`
  (V2-сборка) + `rate-limit-fallback.json`, включается `install.ps1 -EnableFallback`.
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

Чтобы оставить в панели совсем минимум, удали из
`templates/opencode.json.template` модели `gemini-3.5-flash-lite` и
соответствующие звенья из `templates/rate-limit-fallback.json.template`,
затем прогони `install.ps1 -EnableFallback` — скрипт синхронизирует список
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

## Второй провайдер: Cloudflare Workers AI

Кроме Gemini, в `opencode.json` живёт провайдер `cloudflare` (Workers AI).
Он доступен из РФ без VPN, работает через тот же OpenAI-совместимый пакет и
даёт независимую квоту. Подробная справка — `docs/cloudflare-workers-ai.md`.

Коротко, по состоянию на 09.12.2026:

- план — **Workers Free**: 10 000 нейронов в сутки, сброс 00:00 UTC;
- 5 моделей в конфиге, все отвечают `200` и поддерживают инструменты;
  основная — `cloudflare/glm-4.7-flash` (самый дешёвый вход, 131k контекста);
- практический расход — 100–300 запросов в сутки при агентской работе;
- `glm-5.3`, `deepseek-v4.1-flash-1017` и другие платные модели отдают `403`
  на free-плане;
- rate limit — 300 запросов в минуту;
- проверка: `.\check-cloudflare.ps1` (печатает HTTP, ответ и нейроны).

Cloudflare можно добавить последним звеном fallback — тогда при исчерпании всех
ключей Gemini сессия уходит на Workers AI.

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
