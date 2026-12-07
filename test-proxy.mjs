// Проверка прокси: список моделей + генерация + стриминг.
// Использование: node test-proxy.mjs https://gemini-proxy.<sub>.workers.dev <PROXY_TOKEN>
const base = (process.argv[2] || '').replace(/\/$/, '');
const token = process.argv[3] || '';
if (!base) {
  console.error('usage: node test-proxy.mjs <proxy-base-url> [token]');
  process.exit(1);
}
const q = token ? `?token=${encodeURIComponent(token)}` : '';

async function show(label, res) {
  const text = await res.text();
  console.log(`--- ${label}: HTTP ${res.status}`);
  console.log(text.slice(0, 600));
}

await show('models', await fetch(`${base}/v1beta/models${q}`));
await show(
  'generate',
  await fetch(`${base}/v1beta/models/gemini-2.5-flash:generateContent${q}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ contents: [{ parts: [{ text: 'Ответь одной фразой: ты на связи?' }] }] }),
  }),
);
