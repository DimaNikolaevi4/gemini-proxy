# Восстановление на новой машине

Пошагово: от чистого Windows до работающего OpenCode с четырьмя каналами.
Всё, что можно положить в git, лежит в этом репозитории; всё, что нельзя
(ключи), перечислено отдельно и переносится вручную.

## Что нужно заранее

| Компонент | Зачем | Проверка |
| :--- | :--- | :--- |
| Windows + PowerShell 5.1 | все скрипты репозитория | `$PSVersionTable.PSVersion` |
| Node.js 20+ | прокси GigaChat, воркер, плагин fallback | `node --version` |
| Python 3.11+ | `check_gigachat.py`, `quota-check.ps1`-независимая проверка | `py --version` |
| OpenCode (TUI или desktop) | клиент | `opencode --version` |
| Git | клонирование и синхронизация | `git --version` |

Ключи, которых в git нет и не будет:

- `E:\github\secrets\gemini.txt` — 3 ключа Gemini (строки 1/10/19);
- `E:\github\secrets\ai.txt` — токен Cloudflare Workers AI (`cfut_…`) и Account ID;
- `E:\github\secrets\gigachat.txt` — Client ID и Authorization Key GigaChat;
- токены AI Gateway (3 шт.) — выдаются в дашборде Cloudflare, в файлах не лежат.

Папку `E:\github\secrets` переносите отдельно (флешка, менеджер паролей), не
через GitHub.

## Шаги

1. **Клонировать репозиторий.**

   ```powershell
   git clone https://github.com/DimaNikolaevi4/opencode-setup.git E:\github\opencode-setup
   cd E:\github\opencode-setup
   ```

2. **Восстановить секреты.**

   ```powershell
   mkdir E:\github\secrets
   # скопировать туда gemini.txt, ai.txt, gigachat.txt с прошлой машины
   copy templates\secrets.example.txt local\secrets.txt
   notepad local\secrets.txt
   ```

   Заполнить `KEY_1..3` (из `gemini.txt`), `TOKEN_DEFAULT/GW2/GW3` (из панели
   Cloudflare → AI Gateway → Settings → Authentication tokens) и `ACCOUNT_ID`.

3. **Установить провайдеры Gemini.**

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1
   powershell -ExecutionPolicy Bypass -File .\verify.ps1 -SkipNetwork
   powershell -ExecutionPolicy Bypass -File .\verify.ps1
   ```

   Ожидаемо: `RESULT: OK` и три `gateway … HTTP=200`. Если 401 — токен шлюза
   не тот или в файле BOM; если 429 — квота ключа исчерпана, проверить другой.

4. **Добавить токен Cloudflare Workers AI.** Провайдер `cf-workers` уже приходит
   из `templates/opencode.json.template` при `install.ps1`. Нужен только токен
   `cfut_…`: добавьте его в `local/secrets.txt` как `CF_WORKERS_TOKEN` и
   перезапустите `install.ps1`, либо положите в
   `local/cf-workers-ai-token.txt` вручную (UTF-8 без BOM, без кавычек).
   Проверка: `.\verify.ps1` (строка `provider cf-workers`) и
   `.\check-cloudflare.ps1`.

5. **Включить fallback (необязательно).**

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1 -EnableFallback
   powershell -ExecutionPolicy Bypass -File .\test-fallback.ps1
   ```

   Автотест поднимает mock-провайдер с 429 и проверяет реальное переключение.

6. **Поднять GigaChat.**

   ```powershell
   copy gigachat\env.example local\gigachat.env
   notepad local\gigachat.env
   py check_gigachat.py --chat "pong"
   node gigachat\proxy.mjs
   ```

   Провайдер `gigachat` добавить в конфиг по `templates/opencode.example.jsonc`.

7. **Подключить OpenCode Go (если есть подписка).** В OpenCode: `/connect` →
   OpenCode → вход в аккаунт. Это единственный шаг, который нельзя выполнить
   из репозитория: учётная запись живёт в профиле OpenCode.

8. **Проверить конец-в-конец.**

   ```powershell
   opencode run -m gemini-gw/google-ai-studio/gemini-flash-lite-latest "Reply with the single word: pong"
   opencode run -m cf-workers/glm-4.7-flash "Reply with the single word: pong"
   opencode run -m gigachat/GigaChat-3-Lightning "Reply with the single word: pong"
   ```

   Каждая команда должна вернуть `pong` (или `Ping`).

## Что переносится, а что нет

| Переносится из git | Переносится вручную | Не переносится |
| :--- | :--- | :--- |
| скрипты, шаблоны, документация, сертификаты | `local/` с ключами, `E:\github\secrets` | подписка OpenCode Go (вход `/connect`) |
| конфиг провайдеров Gemini (генерируется `install.ps1`) | токены AI Gateway | кэш моделей, история сессий OpenCode |
| настройки fallback | Cloudflare `cfut_…` | — |

## Чек-лист «всё на месте»

- [ ] `verify.ps1` → `RESULT: OK`
- [ ] `check-cloudflare.ps1` → хотя бы одна рабочая модель
- [ ] `check_gigachat.py` → `RESULT: OK`
- [ ] `node gigachat/proxy.mjs` → `/health` отвечает `{"ok":true}`
- [ ] `curl.exe http://127.0.0.1:18081/v1/models` отдаёт список моделей
- [ ] в OpenCode `/models` видно `gemini-gw/*`, `cf-workers/*`, `gigachat/*`
- [ ] `opencode run` отвечает на каждой из трёх моделей
