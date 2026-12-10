# Журнал находок и решений

Здесь копятся разобранные случаи: симптом → как проверяли → причина → что
изменили. Это не замена методикам (`gemini-via-gateway.md`,
`cloudflare-workers-ai.md`, `troubleshooting.md`), а их источник: когда
ошибка разобрана до причины, запись остаётся здесь, а рабочее правило
уходит в соответствующий документ и в шаблон.

Формат записи: дата, симптом, проверка, причина, решение, где закреплено.
Проверяли на OpenCode 2.4.6 (V2), Windows + PowerShell 5.1.

---

## 09.12.2026 — `400 INVALID_ARGUMENT: Function call is missing a thought_signature`

**Симптом.** Длинная сессия на Gemini через `gemini-gw*` падает с
`400 INVALID_ARGUMENT`, в тексте — `function call '…:shell', position 2/7`.

**Проверка.**

1. Прямой curl в OpenAI-совместимый эндпоинт шлюза: ответ содержит
   `tool_calls[0].extra_content.google.thought_signature` (≈224 символа).
2. Повторный запрос с историей, где у tool-call подписи нет → тот же 400.
   С подписью → 200. Значит, это требование Google, а не сбой шлюза.
3. В `opencode.db` (таблица `session_part`) подписи есть: 6 частей с
   `thought_signature` (14 reasoning, 386 tool). Чистая Gemini-сессия с двумя
   вызовами `shell` проходит и через compat-провайдер.

**Причина.** Gemini 3 требует `thoughtSignature` у каждого вызова инструмента
в отправляемой истории. OpenAI-совместимый слой отдаёт подпись в
`extra_content`, а при смешанной истории (модель переключили посреди сессии,
или сессия начиналась на DeepSeek/Cloudflare) у части tool-вызовов подписи
нет. Позиции в ошибке — номера этих частей.

**Решение.**

- Правило: не переключать модель посреди сессии с инструментами; fallback
  держать внутри Gemini.
- Добавлен нативный провайдер `gemini-native` (`@opencode/ai/providers/google`,
  `…/google-ai-studio/v1beta`) — прямой `generateContent`, без compat-слоя.

**Закреплено.** `templates/opencode.json.template`,
`templates/opencode.example.jsonc`, `docs/gemini-via-gateway.md`,
`docs/troubleshooting.md`, README.

---

## 09.12.2026 — `Authentication error` на Cloudflare при рабочем токене

**Симптом.** `opencode run -m cloudflare/glm-4.7-flash` → `Authentication
error`, хотя прямой curl тем же токеном отвечает 200.

**Проверка.**

1. Прямой curl в Workers AI (`/accounts/<id>/ai/v1/chat/completions`) → 200.
2. Провайдер с токеном inline под новым id (`cf-inline`) → `pong`.
3. Тот же конфиг с `{file:…}` под id `cf-file`, `cf-workers` → `pong`.
4. Тот же конфиг под id `cloudflare` → `Authentication error`.

**Причина.** `cloudflare` — id встроенного провайдера OpenCode. Он перекрывает
блок `providers.cloudflare`, игнорирует `settings` (baseURL и ключ) и падает
на своей авторизации. Дело не в токене, не в `{file:…}` и не в аккаунте.

**Решение.** id провайдера переименован в `cf-workers` во всех шаблонах,
скриптах и документации; в `troubleshooting.md` добавлена строка.

**Закреплено.** `templates/opencode.json.template`,
`templates/opencode.example.jsonc`, `verify.ps1`, `check-cloudflare.ps1`,
README, `docs/cloudflare-workers-ai.md`, `docs/troubleshooting.md`,
`docs/restore-new-machine.md`.

---

## 09.12.2026 — два разных аккаунта Cloudflare

**Симптом.** Путаница при настройке: ID аккаунта из AI Gateway не подходит
к Workers AI (и наоборот), ответы 401/403.

**Проверка.** Сверка URL: шлюз —
`gateway.ai.cloudflare.com/v1/<ACCOUNT_ID>/<gateway>/…`, Workers AI —
`api.cloudflare.com/client/v4/accounts/<CF_ACCOUNT_ID>/ai/v1`.

**Причина.** Это два разных аккаунта: AI Gateway `43b8d91b…`, Workers AI
`914c784a…`. Один и тот же идентификатор в обоих местах не работает.

**Уточнение 10.12.2026.** Рабочий аккаунт Workers AI — `914c784a…` (проверено:
`/ai/models/search` → `200`, обычный запрос к `@cf/zai-org/glm-4.7-flash` →
`200`). Ранее записанный `07277dbc…` отвечает `403`, то есть старая запись в
этом журнале и в `secrets.example.txt` была неверной и уже исправлена.

**Решение.** В `local/secrets.txt` отдельные поля `ACCOUNT_ID` и
`CF_ACCOUNT_ID`; `install.ps1` подставляет каждое в свой шаблон.

**Закреплено.** `templates/secrets.example.txt`, `install.ps1`, README,
`docs/cloudflare-workers-ai.md`.

---

## 09.12.2026 — `503` на `gemini-gw3` при рабочем ключе

**Симптом.** Третий шлюз периодически отвечает
`503 model currently experiencing high demand`.

**Проверка.** Серия запросов: 503 × 3, затем 200 × 3 — то есть это временная
перегрузка апстрима, а не конфиг и не ключ.

**Решение.** `verify.ps1` делает повтор с паузой перед тем, как считать шлюз
сломанным; fallback-плагин переключает на следующее звено.

**Закреплено.** `verify.ps1` (retry), `docs/troubleshooting.md`.
