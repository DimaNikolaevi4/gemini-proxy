# Частые ошибки и как их читать

## Сначала — где искать причину

| Симптом | Где смотреть |
| :--- | :--- |
| Модель есть в `/models`, но запрос падает | `verify.ps1`, `check-cloudflare.ps1`, `check_gigachat.py` |
| Ошибка TLS/сертификата | раздел «TLS и русские сертификаты» ниже |
| 401/403 от шлюза | токен AI Gateway или ключ Gemini |
| 429 | квота: свой ключ, шлюз, нейроны Cloudflare или лимит Go |
| Плагин не переключает модель | `update-plugin.ps1`, лог OpenCode |

Полезно: `opencode service status`, `opencode api get /api/info`, лог
`~/.local/share/opencode/log/opencode.log` (`role=server` — провайдеры,
плагины, ошибки запросов). Конфиг применяется на лету; принудительно —
`/reload`.

## TLS и русские сертификаты

Цепочка `ngw.devices.sberbank.ru` (GigaChat) и `platform-api2.max.ru` (MAX)
опирается на русский корневой сертификат Минцифры. В стандартных хранилищах
Windows и Node его нет.

| Инструмент | Симптом | Решение |
| :--- | :--- | :--- |
| `curl.exe` (schannel) | `SEC_E_UNTRUSTED_ROOT`, код `000` | не использовать для этих хостов; для проверки — Python |
| Node | `unable to verify the first certificate` | `NODE_EXTRA_CA_CERTS=E:\github\opencode-setup\certs\russian_ca_bundle.pem` |
| Python | `unable to get local issuer certificate` | `ssl.create_default_context(cafile="…\certs\russian_ca_bundle.pem")` |
| Прокси GigaChat | ошибка уже обработана | бандл подключается в `gigachat/proxy.mjs` автоматически |

Проверка за минуту: если HTTP-код пришёл (даже 404) — TLS в порядке, дело в
запросе; если `000` или ошибка сертификата — TLS.

Сертификаты в `certs/` публичные, их можно и нужно коммитить. Обновить:
скачать с `https://gu-st.ru/content/lending/russian_trusted_root_ca_pem.crt`
и `…_sub_ca_pem.crt`, склеить в `russian_ca_bundle.pem`.

## Ошибки провайдеров

| Код / текст | Значение | Что делать |
| :--- | :--- | :--- |
| `401 AiGatewayError` | неверный или протухший токен шлюза | пересоздать в Cloudflare → AI Gateway → Settings → Authentication token, обновить `local/secrets.txt`, `install.ps1` |
| `401` на ключ Gemini | в файле ключа BOM или лишний перевод строки | перезаписать файл UTF-8 без BOM (`install.ps1` делает это сам) |
| `404` на модель | модель убрана/недоступна ключу | `gemini-2.5-*` отдают 404, использовать `flash-lite-latest` |
| `429` Gemini | дневная квота ключа | подождать сброса (полночь Pacific Time) или уйти на другой ключ; fallback сделает это сам |
| `429` Cloudflare | 10 000 нейронов в сутки выбраны | ждать 00:00 UTC (03:00 МСК), квота аккаунта общая с генерацией постов |
| `403` Cloudflare, «not available on the Workers Free plan» | платная модель | не использовать: `glm-5.3`, `deepseek-v4.1-flash-1017` и др. |
| `Authentication error` на Cloudflare | провайдер назван `cloudflare` — id занят встроенным провайдером OpenCode, настройки игнорируются | переименовать провайдера в `cf-workers` (так в шаблоне) |
| `503` | временная недоступность шлюза/апстрима | повторить позже |
| `400 INVALID_ARGUMENT`, `Function call is missing a thought_signature` | в истории сессии есть вызовы инструментов без подписи Gemini (например, модель переключали посреди сессии) | начать новую сессию на Gemini или не смешивать модели в одной сессии; см. `gemini-via-gateway.md`, раздел про нативный канал |
| `Free usage limit reached` | исчерпан бесплатный лимит OpenCode | подождать или подключить Go / другой канал |
| `ECONNREFUSED 127.0.0.1:18081` | не запущен прокси GigaChat | `node gigachat\proxy.mjs` |
| `Model unavailable: …` | модели нет в конфиге или провайдер неактивен | проверить `providers.<id>.models` и `verify.ps1` |

## Fallback-плагин

- **Не загружается.** Версия 1.x собрана под V1 API плагинов. Нужна сборка из
  dist-tag `opencode-v2` (сейчас `2.1.1`): `update-plugin.ps1` берёт версию
  только оттуда и не даёт поставить `latest`.
- **Не переключает.** Проверить `rate-limit-fallback.json`: цепочка должна
  ссылаться на существующие модели (`verify.ps1` это проверяет). Автотест —
  `test-fallback.ps1` (mock 429 → реальный ответ со следующего звена).
- **Слишком долгая пауза.** `cooldownMs` по умолчанию 15 минут и удваивается
  при каждом новом исчерпании; изменить: `install.ps1 -EnableFallback -CooldownMinutes 5`.

## GigaChat

- **`OAuth 400`** — неверный `Authorization Key` (это `base64(Client ID:Client Secret)`,
  не Client Secret сам по себе) или истёк срок действия ключа в кабинете.
- **Пустой `content`** — слишком маленький `max_tokens`, модель потратила бюджет
  на рассуждение. Давать 50–100+.
- **Прокси отвечает 502** — смотрите его stderr: там код апстрима и текст
  ошибки без секретов.

## Чего не делать

- Не отключать проверку TLS «чтобы заработало» (например, `-k` в curl или
  `rejectUnauthorized: false`) — это скрывает причину и открывает перехват.
- Не коммитить `local/`, `secrets.txt`, `models-status.json`, `*.bak-*`.
- Не ставить `latest` fallback-плагина: это V1-ветка.
