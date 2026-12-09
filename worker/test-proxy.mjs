// Проверка прокси: список моделей, генерация и стриминг.
// Использование: node test-proxy.mjs https://gemini-proxy.<sub>.workers.dev <PROXY_TOKEN>
const base = (process.argv[2] || '').replace(/\/$/, '');
const token = process.argv[3] || '';
if (!base) {
  console.error('usage: node test-proxy.mjs <proxy-base-url> [token]');
  process.exit(1);
}
const q = token ? `?token=${encodeURIComponent(token)}` : '';
const MODEL = 'gemini-flash-lite-latest';

async function show(label, res) {
  const text = await res.text();
  console.log(`--- ${label}: HTTP ${res.status}`);
  console.log(text.slice(0, 600));
  return res;
}

const body = JSON.stringify({ contents: [{ parts: [{ text: 'Ответь одной фразой: ты на связи?' }] }] });

await show('models', await fetch(`${base}/v1beta/models${q}`));
await show(
  'generate',
  await fetch(`${base}/v1beta/models/${MODEL}:generateContent${q}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body,
  }),
);

// Стриминг SSE: печатаем куски по мере прихода
const streamRes = await fetch(`${base}/v1beta/models/${MODEL}:streamGenerateContent?alt=sse${q}`, {
  method: 'POST',
  headers: { 'content-type': 'application/json' },
  body,
});
console.log(`--- stream: HTTP ${streamRes.status}`);
if (streamRes.body) {
  const reader = streamRes.body.getReader();
  const decoder = new TextDecoder();
  let chunks = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    chunks++;
    const text = decoder.decode(value, { stream: true });
    process.stdout.write(text.slice(0, 200));
  }
  console.log(`\n--- stream: ${chunks} chunk(s)`);
}
