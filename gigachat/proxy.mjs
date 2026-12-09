/**
 * Локальный прокси GigaChat (Сбер) для OpenCode.
 *
 * Зачем прокси, а не провайдер напрямую:
 *   1. GigaChat выдаёт access token на 30 минут — статический ключ в конфиге
 *      OpenCode протух бы. Прокси сам обновляет токен.
 *   2. TLS-цепочка Сбера опирается на русский корневой сертификат, которого нет
 *      в хранилище Node. Прокси подключает бандл из certs/.
 *
 * Наружу отдаёт OpenAI-совместимый API:
 *   GET  /v1/models
 *   POST /v1/chat/completions   (в том числе stream: true — SSE)
 *   POST /v1/embeddings
 *   GET  /health
 *
 * Запуск:  node gigachat/proxy.mjs
 * Ключи:   local/gigachat.env (см. local/gigachat.env.example) или переменные
 *          окружения GIGACHAT_AUTH_KEY / GIGACHAT_CLIENT_ID.
 */
import http from 'node:http';
import https from 'node:https';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.dirname(HERE);

function readEnvFile(file) {
  const out = {};
  if (!fs.existsSync(file)) return out;
  for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
    const s = line.trim();
    if (!s || s.startsWith('#')) continue;
    const i = s.indexOf('=');
    if (i < 0) continue;
    out[s.slice(0, i).trim()] = s.slice(i + 1).trim();
  }
  return out;
}

const fileEnv = readEnvFile(path.join(ROOT, 'local', 'gigachat.env'));
const env = (name, fallback) => process.env[name] ?? fileEnv[name] ?? fallback;

const AUTH_KEY = env('GIGACHAT_AUTH_KEY');
const SCOPE = env('GIGACHAT_SCOPE', 'GIGACHAT_API_PERS');
const OAUTH_URL = new URL(env('GIGACHAT_OAUTH', 'https://ngw.devices.sberbank.ru:9443/api/v2/oauth'));
const API_BASE = new URL(env('GIGACHAT_BASE', 'https://api.giga.chat/v1'));
const PORT = Number(env('GIGACHAT_PORT', '18081'));
const HOST = env('GIGACHAT_HOST', '127.0.0.1');
const CA_FILE = path.join(ROOT, 'certs', 'russian_ca_bundle.pem');

if (!AUTH_KEY) {
  console.error('Нет GIGACHAT_AUTH_KEY: заполните local/gigachat.env (см. local/gigachat.env.example).');
  process.exit(1);
}

const ca = fs.existsSync(CA_FILE) ? fs.readFileSync(CA_FILE) : undefined;
if (!ca) console.error(`ВНИМАНИЕ: нет ${CA_FILE}, TLS может не пройти.`);

const agent = new https.Agent({ ca, keepAlive: true });

let token = null;          // { value, expiresAt }
let tokenPending = null;   // Promise, чтобы не запрашивать токен параллельно

function requestJson(url, options, body) {
  return new Promise((resolve, reject) => {
    const req = https.request(url, { ...options, agent }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const text = Buffer.concat(chunks).toString('utf8');
        let json = null;
        try { json = JSON.parse(text); } catch { /* не JSON */ }
        resolve({ status: res.statusCode, headers: res.headers, text, json });
      });
    });
    req.on('error', reject);
    if (body) req.write(body);
    req.end();
  });
}

async function fetchToken() {
  const body = `scope=${encodeURIComponent(SCOPE)}`;
  const res = await requestJson(OAUTH_URL, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/x-www-form-urlencoded',
      Accept: 'application/json',
      RqUID: crypto.randomUUID(),
      Authorization: `Basic ${AUTH_KEY}`,
      'Content-Length': Buffer.byteLength(body),
    },
  }, body);
  if (res.status !== 200 || !res.json?.access_token) {
    throw new Error(`OAuth ${res.status}: ${res.text.slice(0, 300)}`);
  }
  token = {
    value: res.json.access_token,
    expiresAt: Number(res.json.expires_at) || Date.now() + 25 * 60 * 1000,
  };
  return token.value;
}

async function getToken(force = false) {
  if (!force && token && Date.now() < token.expiresAt - 90_000) return token.value;
  if (!tokenPending) {
    tokenPending = fetchToken().finally(() => { tokenPending = null; });
  }
  return tokenPending;
}

function sendJson(res, code, data) {
  const body = JSON.stringify(data);
  res.writeHead(code, { 'content-type': 'application/json; charset=utf-8', 'content-length': Buffer.byteLength(body) });
  res.end(body);
}

function readBody(req, limit = 32 * 1024 * 1024) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (c) => {
      size += c.length;
      if (size > limit) { reject(new Error('body too large')); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

function upstreamPath(incoming) {
  const basePath = API_BASE.pathname.replace(/\/$/, ''); // /v1
  const rest = incoming.replace(/^\/v1/, '');
  return basePath + (rest || '');
}

async function forward(req, res, body) {
  const url = new URL(API_BASE.origin + upstreamPath(req.url.split('?')[0]) + (req.url.includes('?') ? '?' + req.url.split('?')[1] : ''));
  const started = Date.now();
  let code, headers, stream;

  for (let attempt = 0; attempt < 2; attempt++) {
    const tk = await getToken(attempt > 0);
    const result = await new Promise((resolve, reject) => {
      const headersOut = {
        Authorization: `Bearer ${tk}`,
        Accept: req.headers.accept || 'application/json',
      };
      if (body.length) {
        headersOut['Content-Type'] = req.headers['content-type'] || 'application/json';
        headersOut['Content-Length'] = body.length;
      }
      const r = https.request(url, { method: req.method, headers: headersOut, agent }, resolve);
      r.on('error', reject);
      if (body.length) r.write(body);
      r.end();
    });

    code = result.statusCode;
    headers = result.headers;
    stream = result;
    if (code !== 401) break;
    // 401 — токен протух раньше времени: обновляем и повторяем один раз
    stream.resume();
  }

  const outHeaders = { 'content-type': headers['content-type'] || 'application/json; charset=utf-8' };
  if (headers['cache-control']) outHeaders['cache-control'] = headers['cache-control'];
  res.writeHead(code, outHeaders);
  stream.pipe(res);
  stream.on('end', () => {
    console.error(`${req.method} ${url.pathname} -> ${code} (${Date.now() - started} мс)`);
  });
}

const server = http.createServer(async (req, res) => {
  try {
    if (req.method === 'GET' && (req.url === '/health' || req.url === '/')) {
      const ttl = token ? Math.round((token.expiresAt - Date.now()) / 1000) : null;
      return sendJson(res, 200, { ok: true, tokenTtlSec: ttl, upstream: API_BASE.href, modelsCached: false });
    }
    if (req.method === 'GET' && req.url.startsWith('/v1/models')) {
      return await forward(req, res, Buffer.alloc(0));
    }
    if (req.method === 'POST' && (req.url.startsWith('/v1/chat/completions') || req.url.startsWith('/v1/embeddings'))) {
      const body = await readBody(req);
      return await forward(req, res, body);
    }
    sendJson(res, 404, { error: { message: `нет маршрута ${req.method} ${req.url}` } });
  } catch (err) {
    console.error('ОШИБКА:', err.message);
    if (!res.headersSent) sendJson(res, 502, { error: { message: String(err.message || err) } });
    else res.end();
  }
});

server.listen(PORT, HOST, () => {
  console.error(`GigaChat proxy: http://${HOST}:${PORT}/v1  (upstream ${API_BASE.href})`);
});
