# GigaChat через локальный шлюз gpt2giga

Рабочая схема на этой машине (проверено 11.12.2026):

```
OpenCode  →  http://127.0.0.1:8090/v1  →  gpt2giga  →  https://api.giga.chat/v1
```

## Почему gpt2giga, а не самописный прокси

`gigachat/proxy.mjs` — простой passthrough. Он годится для чата, но не переводит
семантику GigaChat в формат OpenAI:

- `GigaChat-3-Ultra` возвращает вызов инструмента **XML-ом в `content`**
  (`<tool_calls><invoke …>`), а не в поле `tool_calls` — OpenCode его не видит;
- `GigaChat-2-Max` через passthrough возвращает пустой `content` без вызова.

`gpt2giga` (проект ai-forever, MIT) делает полноценный маппинг: отдаёт
`tool_calls`, хранит `tools_state_id`, корректно принимает `role: tool` с
результатом, нормализует схемы функций. Поэтому в OpenCode агентская работа
идёт именно через него.

## Что где лежит

| Путь | Что |
| :--- | :--- |
| `gpt2giga/.env` | ключи GigaChat, порт, API-ключ шлюза (в `.gitignore`) |
| `gpt2giga/.venv` | отдельное Python-окружение с `gpt2giga==0.3.2` |
| `gpt2giga/run.py` | точка входа для `pythonw` (без окна консоли) |
| `gpt2giga/supervisor.py` | сторож: health-check, перезапуск, обновление CA |
| `gpt2giga/build_ca_bundle.py` | сборка `certs/windows_ca_bundle.pem` |
| `gpt2giga/removed-autostart/` | старый ярлык автозагрузки и `.bat` (на случай отката) |
| `local/gpt2giga-key.txt` | API-ключ шлюза для `opencode.json` |

## Автозапуск без окна

В автозагрузке Windows зарегистрирована запись:

```
HKCU\Software\Microsoft\Windows\CurrentVersion\Run → GigaChatProxy
"E:\github\opencode-setup\gpt2giga\.venv\Scripts\pythonw.exe" "E:\github\opencode-setup\gpt2giga\supervisor.py"
```

`pythonw.exe` не создаёт консоль — окна при входе в систему нет вообще.
Старый ярлык `start-gpt2giga.lnk` из папки «Автозагрузка» удалён (копия — в
`removed-autostart/`), он и открывал то самое окно.

Супервизор каждые 5 минут проверяет `/v1/models` и поднимает шлюз заново, если
тот упал. Второй экземпляр не запускается (защита локальным портом 8099).

## TLS: почему нужен свой бандл CA

Часть HTTPS-соединений на машине проходит через антивирус (перевыпуск
сертификатов локальным корнем), а `api.giga.chat` использует российский
корневой сертификат Минцифры. Без обоих наборов запрос падает с
`self-signed certificate in certificate chain`.

`build_ca_bundle.py` собирает `certs/windows_ca_bundle.pem` из хранилища
Windows (ROOT) и добавляет `certs/russian_ca_bundle.pem`. Супервизор
пересобирает бандл раз в 7 дней — сам, при запуске.

## Проверка

```powershell
# шлюз жив?
curl.exe -H "Authorization: Bearer <ключ из local/gpt2giga-key.txt>" http://127.0.0.1:8090/v1/models

# OpenCode видит провайдера?
& "$env:APPDATA\ai.opencode.desktop\cli\2.5.1-x64\opencode-cli.exe" models | Select-String gigachat

# реальный ответ модели
& "$env:APPDATA\ai.opencode.desktop\cli\2.5.1-x64\opencode-cli.exe" run -m gigachat/GigaChat-3-Ultra "pong"

# агентская работа (чтение файла инструментом)
& "$env:APPDATA\ai.opencode.desktop\cli\2.5.1-x64\opencode-cli.exe" run --auto -m gigachat/GigaChat-3-Ultra "Прочитай secret.txt и назови код"
```

## Провайдер в OpenCode

Провайдер `gigachat` в `~/.config/opencode/opencode.json`:

```jsonc
"gigachat": {
  "name": "GigaChat (Сбер) через локальный gpt2giga",
  "package": "@opencode/ai/providers/openai-compatible",
  "settings": {
    "baseURL": "http://127.0.0.1:8090/v1",
    "apiKey": "{file:E:/github/opencode-setup/local/gpt2giga-key.txt}"
  },
  "models": {
    "GigaChat-3-Ultra":     { "name": "GigaChat 3 Ultra (Сбер)",     "limit": { "context": 128000, "output": 8000 } },
    "GigaChat-3-Pro":       { "name": "GigaChat 3 Pro (Сбер)",       "limit": { "context": 128000, "output": 8000 } },
    "GigaChat-3-Lightning": { "name": "GigaChat 3 Lightning (Сбер)", "limit": { "context": 128000, "output": 8000 } },
    "GigaChat-2-Max":       { "name": "GigaChat 2 Max (Сбер)",       "limit": { "context": 128000, "output": 8000 } },
    "GigaChat-2":           { "name": "GigaChat 2 (Сбер)",           "limit": { "context": 128000, "output": 8000 } }
  }
}
```

После первого добавления провайдера приложение OpenCode нужно перезапустить —
конфиг читается при старте.

## Диагностика

| Симптом | Причина | Что делать |
| :--- | :--- | :--- |
| `self-signed certificate in certificate chain` | устарел бандл CA (антивирус/Минцифры) | удалить `certs/windows_ca_bundle.pem`, перезапустить супервизор |
| `ECONNREFUSED 127.0.0.1:8090` | шлюз не запущен | `python gpt2giga/supervisor.py --once` |
| `401` от шлюза | неверный API-ключ | сверить с `local/gpt2giga-key.txt` и `GPT2GIGA_API_KEY` в `.env` |
| `429` от GigaChat | квота `GIGACHAT_API_PERS` | подождать; канал годится как резерв, а не основной |
| `422 invalid function result` | результат инструмента — не один валидный JSON | так устроен GigaChat: отдавать один JSON-объект |

Логи: `gpt2giga/supervisor.log` (события сторожа), `gpt2giga/gpt2giga.log`
(запросы шлюза), `gpt2giga/proxy.err.log` (stderr процесса).

## Безопасность

- Шлюз слушает только `127.0.0.1`, снаружи недоступен.
- Ключи — в `gpt2giga/.env` и `local/gpt2giga-key.txt`; оба файла в `.gitignore`.
- Логи не содержат токенов и тел запросов.
