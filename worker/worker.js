/**
 * Gemini API reverse proxy for Cloudflare Workers.
 *
 * Зачем: прямой доступ к generativelanguage.googleapis.com из РФ блокируется
 * по геолокации ("User location is not supported for the API use").
 * Воркер ходит в Google со стороны edge-сети Cloudflare и пробрасывает ответ
 * клиенту как есть (включая стриминг SSE).
 *
 * Переменные окружения (секреты):
 *   GEMINI_API_KEY — ключ Google AI Studio / Gemini API
 *   PROXY_TOKEN    — необязательный общий секрет для доступа к прокси
 *
 * Использование:
 *   https://<worker>/v1beta/models
 *   https://<worker>/v1beta/models/gemini-2.5-flash:generateContent
 *   https://<worker>/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse
 *   https://<worker>/v1beta/openai/chat/completions   (OpenAI-совместимый режим)
 */

const UPSTREAM = 'https://generativelanguage.googleapis.com';

const CORS_HEADERS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, PUT, DELETE, PATCH, OPTIONS',
  'access-control-allow-headers': '*',
  'access-control-max-age': '86400',
};

function withCors(resp) {
  const out = new Response(resp.body, resp);
  for (const [k, v] of Object.entries(CORS_HEADERS)) out.headers.set(k, v);
  return out;
}

function json(data, status = 200) {
  return new Response(JSON.stringify(data, null, 2), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8' },
  });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === 'OPTIONS') return withCors(new Response(null, { status: 204 }));

    // Проверка доступа к прокси (если задан PROXY_TOKEN)
    if (env.PROXY_TOKEN) {
      const provided =
        url.searchParams.get('token') ||
        request.headers.get('x-proxy-token') ||
        (request.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
      if (provided !== env.PROXY_TOKEN) {
        return withCors(json({ error: 'unauthorized', hint: 'передайте ?token=... или x-proxy-token' }, 401));
      }
    }

    if (url.pathname === '/' || url.pathname === '/health') {
      return withCors(
        json({
          ok: true,
          upstream: UPSTREAM,
          has_key: Boolean(env.GEMINI_API_KEY),
          examples: {
            models: `${url.origin}/v1beta/models`,
            generate: `${url.origin}/v1beta/models/gemini-2.5-flash:generateContent`,
            stream: `${url.origin}/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse`,
            openai: `${url.origin}/v1beta/openai/chat/completions`,
          },
        }),
      );
    }

    if (!env.GEMINI_API_KEY) {
      return withCors(json({ error: 'GEMINI_API_KEY не задан в переменных воркера' }, 500));
    }

    // Проксируем только разрешённые пути Gemini API
    if (!/^\/(v1|v1beta|v1alpha)\//.test(url.pathname)) {
      return withCors(json({ error: 'not found', hint: 'ожидается путь /v1beta/...' }, 404));
    }

    // Не пробрасываем наружу собственный токен прокси и ключ клиента
    const upstreamUrl = new URL(UPSTREAM + url.pathname);
    for (const [k, v] of url.searchParams) {
      if (k === 'token' || k === 'key') continue;
      upstreamUrl.searchParams.append(k, v);
    }

    const headers = new Headers(request.headers);
    headers.delete('host');
    headers.delete('x-proxy-token');
    headers.delete('authorization');
    headers.delete('x-goog-api-key');
    headers.set('x-goog-api-key', env.GEMINI_API_KEY);

    const init = {
      method: request.method,
      headers,
      body: ['GET', 'HEAD'].includes(request.method) ? undefined : request.body,
      redirect: 'follow',
    };

    try {
      const resp = await fetch(upstreamUrl.toString(), init);
      const outHeaders = new Headers(resp.headers);
      outHeaders.delete('content-encoding'); // тело уже распаковано edge-слоем
      outHeaders.delete('content-length');
      return withCors(new Response(resp.body, { status: resp.status, statusText: resp.statusText, headers: outHeaders }));
    } catch (e) {
      return withCors(json({ error: 'upstream_failed', message: String(e) }, 502));
    }
  },
};
