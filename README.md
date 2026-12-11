# opencode-setup — OpenCode: провайдеры, установка, проверка

Репозиторий про то, как OpenCode на этой машине подключён к моделям, и как
повторить это на другой машине. Раньше назывался `gemini-proxy`; 09.12.2026
переименован и расширен: теперь здесь не только Gemini, но и Cloudflare
Workers AI, GigaChat (Сбер) и OpenCode Go.

Канонический обзор для всех репозиториев — `E:\github\kalendar\docs\opencode-setup.md`.
Этот README — рабочая инструкция: что где лежит и что запускать.

## Четыре канала к моделям

| Канал | Провайдер в OpenCode | Что даёт | Где ключ |
| :--- | :--- | :--- | :--- |
| **Gemini** через Cloudflare AI Gateway | `gemini-gw`, `gemini-gw2`, `gemini-gw3` | 3 ключа × 2 модели, ~3000 запросов в сутки, обход блокировки из РФ | `local/key1-3.txt`, `local/token1-3.txt` (из `E:\github\secrets\gemini.txt`, строки 1/10/19) |
| **Gemini нативно** через тот же шлюз | `gemini-native` | 2 модели на ключе key1; прямой `generateContent`, надёжнее с инструментами (thought_signature) | `local/key1.txt`, `local/token1.txt` |
| **Cloudflare Workers AI** | `cf-workers` | 10 000 нейронов в сутки, 5 моделей, работает без VPN | `local/cf-workers-ai-token.txt` (из env `CLOUDFLARE_API_TOKEN`); аккаунт — `CF_ACCOUNT_ID` в `secrets.txt` |
| **GigaChat (Сбер)** | `gigachat` (через локальный шлюз gpt2giga) | российский API, модели GigaChat-3 / GigaChat-2, инструменты (tool calling) | `gpt2giga/.env` (из `E:\github\secrets\gigachat.txt`) |
| **OpenCode Go** | `opencode` | подписка OpenCode, модели `opencode/<id>`, оплата по подписке | аккаунт OpenCode, вход через `/connect` |

Первые два работают автоматически и бесплатно. GigaChat — по требованию, через
локальный прокси (токен живёт 30 минут, прокси его обновляет). OpenCode Go —
платная подписка, включается в один шаг через `/connect`.

С инструментами Gemini 3 капризен к истории: каждый прошлый вызов инструмента
должен нести `thoughtSignature`. Если сессию начинали на другой модели и потом
переключились на Gemini, приходит `400 Function call is missing a
thought_signature`. Тогда — новая сессия; для Gemini-сессий удобнее
`gemini-native` (подробно — `docs/gemini-via-gateway.md`).

Подробно по каждому каналу — в `docs/`:

| Документ | О чём |
| :--- | :--- |
| `docs/gemini-via-gateway.md` | Gemini через AI Gateway: ключи, шлюзы, установка, модели, fallback при 429 |
| `docs/cloudflare-workers-ai.md` | Workers AI: модели, квоты, расход нейронов, проверка |
| `docs/gigachat-sber.md` | GigaChat: OAuth, прокси, модели, ограничения |
| `docs/gpt2giga.md` | GigaChat через локальный шлюз gpt2giga: автозапуск, супервизор, TLS, проверка |
| `docs/opencode-go.md` | OpenCode Go и Console: подписка, модели, чем отличается от бесплатных каналов |
| `docs/restore-new-machine.md` | восстановление на чистой машине: пошагово, с проверками |
| `docs/troubleshooting.md` | 401 / 429 / 503, TLS и русские корневые сертификаты, частые ошибки |
| `docs/findings.md` | журнал разобранных случаев: симптом → проверка → причина → где закреплено |

## Быстрый старт (новая машина)

```powershell
git clone https://github.com/DimaNikolaevi4/opencode-setup.git E:\github\opencode-setup
cd E:\github\opencode-setup

# 1. Ключи Gemini и токены шлюзов
copy templates\secrets.example.txt local\secrets.txt
notepad local\secrets.txt          # 7 обязательных полей + CF_ACCOUNT_ID

# токен Workers AI — одна строка cfut_… без перевода строки и без кавычек
[IO.File]::WriteAllText("$PWD\local\cf-workers-ai-token.txt", $env:CLOUDFLARE_API_TOKEN.Trim().Trim('"'), (New-Object System.Text.UTF8Encoding $false))

# 2. Конфиг OpenCode: провайдеры gemini-gw* + политика на отключение google
powershell -ExecutionPolicy Bypass -File .\install.ps1

# 3. Проверка конфига и трёх шлюзов
powershell -ExecutionPolicy Bypass -File .\verify.ps1

# 4. Fallback при 429 (необязательно)
powershell -ExecutionPolicy Bypass -File .\install.ps1 -EnableFallback
powershell -ExecutionPolicy Bypass -File .\test-fallback.ps1

# 5. Cloudflare Workers AI (провайдер уже в конфиге, проверка — вручную)
powershell -ExecutionPolicy Bypass -File .\check-cloudflare.ps1

# 6. GigaChat (по требованию)
copy gigachat\env.example local\gigachat.env
notepad local\gigachat.env         # Client ID и Authorization Key
node gigachat\proxy.mjs            # держать запущенным, пока нужен GigaChat
```

Перезапуск OpenCode не нужен: конфиг подхватывается на лету. Модель
выбирается в панели `/models`.

## Состав репозитория

```
opencode-setup/
  README.md                     — этот файл
  install.ps1                   — установка провайдеров Gemini в ~/.config/opencode/opencode.json
  verify.ps1                    — проверка файлов, конфига и трёх шлюзов
  test-fallback.ps1             — автотест переключения при 429 (mock-провайдер)
  update-plugin.ps1             — безопасное обновление fallback-плагина
  check-cloudflare.ps1          — проверка моделей Workers AI и расхода нейронов
  quota-check.ps1               — статус моделей по трём шлюзам → models-status.json
  check_gigachat.py             — проверка OAuth и моделей GigaChat
  docs\                         — методики по каждому каналу
  templates\                    — шаблоны конфига OpenCode, fallback и secrets
  gigachat\proxy.mjs            — локальный OpenAI-совместимый прокси GigaChat
  gigachat\env.example          — образец local/gigachat.env
  certs\                        — публичные корневые сертификаты Минцифры (TLS Сбера и MAX)
  worker\                       — необязательный свой прокси Gemini на Cloudflare Workers
  local\                        — ключи и токены, в .gitignore
```

## Правила

1. **Секреты — только в `local/`** (каталог в `.gitignore`) и в `E:\github\secrets\`.
   В git, посты, отчёты и переписку ключи не попадают.
2. **Файлы ключей — UTF-8 без BOM.** `{file:...}` в конфиге читает файл целиком;
   BOM попадёт в значение ключа и даст 401.
3. **Не менять соответствие «ключ → шлюз»** без перепроверки: `verify.ps1`
   пингует все три шлюза и покажет расхождение.
4. **Цепочка fallback и список моделей** управляются шаблонами в `templates/`:
   правится шаблон, затем `install.ps1 -EnableFallback`.
5. **`certs/`** — публичные сертификаты, их можно и нужно коммитить: без них
   на новой машине не пройдёт TLS до GigaChat (и до API MAX).
6. **Находки не терять.** Разобранный случай записывается в `docs/findings.md`
   (симптом → проверка → причина), а рабочее правило — в профильный документ
   и в шаблон, чтобы оно воспроизводилось на новой машине.
