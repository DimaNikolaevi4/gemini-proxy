# GigaChat (Сбер) в OpenCode

> **Актуальная схема на этой машине (11.12.2026) — через `gpt2giga`,
> см. `docs/gpt2giga.md`.** Ниже описан более ранний вариант с самописным
> прокси `gigachat/proxy.mjs`: он годится для чата, но не умеет вызовы
> инструментов в формате OpenAI, поэтому для агентской работы не подходит.

## Что это

GigaChat API — российский LLM-сервис Сбера. Для OpenCode он ценен тем, что
работает из РФ без прокси и без VPN, а интерфейс чата совместим с OpenAI:
`POST /v1/chat/completions`. Поэтому в OpenCode он подключается обычным
`@opencode/ai/providers/openai-compatible`.

Проверено 09.12.2026 на этой машине: OAuth проходит, модели отвечают,
стриминг SSE работает.

## Два хоста и два набора моделей

| Хост | Что | Модели (09.12.2026) |
| :--- | :--- | :--- |
| `ngw.devices.sberbank.ru:9443/api/v2/oauth` | получение access token (OAuth) | — |
| `api.giga.chat/v1` | актуальный API, новые модели | `GigaChat-3-Ultra`, `GigaChat-3-Pro`, `GigaChat-3-Lightning`, `GigaChat-2`, `GigaChat-2-Max`, `GigaChat-2-Pro`, эмбеддинги |
| `gigachat.devices.sberbank.ru/api/v1` | старый хост, ещё работает | `GigaChat`, `GigaChat-2`, `GigaChat-2-Max/Pro`, `GigaChat-Max/Pro/Plus`, эмбеддинги |

Рабочий вариант — `api.giga.chat/v1`: там есть третье поколение
(`GigaChat-3-Ultra/Pro/Lightning`). Старый хост оставлен как резерв.

## Почему нужен локальный прокси

Две причины, обе технические:

1. **Токен живёт 30 минут.** OAuth отдаёт `access_token` и `expires_at`;
   статический ключ в конфиге OpenCode протух бы через полчаса. Прокси
   запрашивает новый токен заранее и повторяет запрос при 401.
2. **TLS-цепочка Сбера опирается на русский корневой сертификат** (Минцифры).
   В Windows и в Node его нет по умолчанию: `curl.exe` (schannel) падает с
   `SEC_E_UNTRUSTED_ROOT`, Node — с `unable to verify the first certificate`.
   Прокси подключает бандл `certs/russian_ca_bundle.pem`.

Тот же бандл нужен для API MAX (`platform-api2.max.ru`) — см. `MAX/AGENTS.md`,
раздел 5.

Схема: **OpenCode → `http://127.0.0.1:18081/v1` (прокси) → OAuth → `api.giga.chat`**.

## Настройка

1. Ключи. В `E:\github\secrets\gigachat.txt` лежат `Client ID`,
   `Authorization Key` и `Scope` (`GIGACHAT_API_PERS`).
   `Authorization Key` — это `base64(Client ID:Client Secret)`, он передаётся
   в заголовке `Authorization: Basic …` при получении токена.

2. Файл для прокси:

   ```powershell
   copy gigachat\env.example local\gigachat.env
   notepad local\gigachat.env
   ```

   ```ini
   GIGACHAT_CLIENT_ID=<uuid клиента>
   GIGACHAT_AUTH_KEY=<Authorization key>
   GIGACHAT_SCOPE=GIGACHAT_API_PERS
   ```

   `local/` в `.gitignore`: ключи в репозиторий не попадают.

3. Запуск прокси (держать открытым, пока нужен GigaChat):

   ```powershell
   node gigachat\proxy.mjs
   # GigaChat proxy: http://127.0.0.1:18081/v1  (upstream https://api.giga.chat/v1)
   ```

4. Проверка:

   ```powershell
   curl.exe http://127.0.0.1:18081/health
   curl.exe http://127.0.0.1:18081/v1/models
   ```

5. Провайдер в `~/.config/opencode/opencode.json` (добавить в `providers`):

   ```jsonc
   "gigachat": {
     "name": "GigaChat (Сбер) via local proxy",
     "package": "@opencode/ai/providers/openai-compatible",
     "settings": {
       "baseURL": "http://127.0.0.1:18081/v1",
       "apiKey": "local-proxy"
     },
     "models": {
       "GigaChat-3-Ultra":     { "name": "GigaChat 3 Ultra (Сбер)" },
       "GigaChat-3-Pro":       { "name": "GigaChat 3 Pro (Сбер)" },
       "GigaChat-3-Lightning": { "name": "GigaChat 3 Lightning (Сбер)" },
       "GigaChat-2":           { "name": "GigaChat 2 (Сбер)" }
     }
   }
   ```

   Модель в панели: `gigachat/GigaChat-3-Ultra`. Перезапуск OpenCode не нужен.

6. Автозапуск (необязательно). Прокси — обычный Node-процесс; если GigaChat
   нужен постоянно, положите ярлык на `node gigachat\proxy.mjs` в автозагрузку
   Windows. Без запущенного прокси модели `gigachat/*` в панели есть, но
   отвечают ошибкой соединения — на остальные каналы это не влияет.

## Проверка без OpenCode

`check_gigachat.py` — отдельная проверка ключа и API (Python 3, без зависимостей):

```powershell
py check_gigachat.py                      # OAuth + список моделей
py check_gigachat.py --chat "Привет"      # ещё и короткий ответ моделью
py check_gigachat.py --secrets E:\github\secrets\gigachat.txt
```

Скрипт берёт `Client ID` и `Authorization Key` из файла секретов (или из
`local/gigachat.env`), сам подставляет `certs/russian_ca_bundle.pem`, печатает
статус и модели. Ключ в вывод не попадает.

## Ограничения и особенности

- **Квота.** `GIGACHAT_API_PERS` — бесплатный пакет для физлиц; лимиты
  смотрите в личном кабинете GigaChat API. Для регулярной агентской работы
  канал годится как резерв, а не как основной.
- **Инструменты (tool calling).** Формат OpenAI-совместимый, но поддержка
  функций у моделей разная: перед агентскими задачами проверьте на своей
  модели. Если инструменты не нужны — канал работает стабильно.
- **Стриминг** — обычный SSE, прокси пробрасывает его без буферизации
  (проверено: чанки `data: {...}` приходят по мере генерации).
- **Эмбеддинги** — `POST /v1/embeddings` через тот же прокси; в OpenCode они
  не используются, но скриптам пригодятся.
- **`max_tokens`** — GigaChat считает бюджет строго; для тестов давайте хотя бы
  50–100, иначе ответ может прийти пустым.

## Безопасность

- `Authorization Key` — секрет: он даёт доступ к вашему аккаунту GigaChat.
  Хранить только в `E:\github\secrets\gigachat.txt` и `local/gigachat.env`.
- Прокси слушает `127.0.0.1` (не `0.0.0.0`) и не требует ключа: снаружи
  машины он недоступен. Менять `GIGACHAT_HOST` без необходимости не нужно.
- Логи прокси печатают только метод, путь и HTTP-код — ни токенов, ни тел
  запросов.
