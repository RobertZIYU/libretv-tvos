// LibreTV sync: username/password accounts holding one small document of watch history and favorites.
// Clients send their whole state; entries are merged per title, newest change wins, deletions kept as tombstones.

const PBKDF2_ITERATIONS = 20000; // Workers' free plan allows ~10 ms of CPU per request.
const TOMBSTONE_TTL_MS = 90 * 24 * 3600 * 1000;
const MAX_HISTORY = 200;
const MAX_FAVORITES = 500;
const MAX_BODY_BYTES = 512 * 1024;

const HISTORY_FIELDS = ['title', 'year', 'pic', 'typeName', 'sourceName', 'sourceURL', 'sourceKey', 'vodId',
  'episodeIndex', 'episodeName', 'episodeCount', 'position', 'duration', 'updatedAt', 'deleted'];
const FAVORITE_FIELDS = ['title', 'year', 'pic', 'typeName', 'sourceName', 'sourceURL', 'sourceKey', 'vodId', 'updatedAt', 'deleted'];

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type',
  'Access-Control-Max-Age': '86400',
};

const json = (body, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { 'Content-Type': 'application/json; charset=utf-8', ...CORS },
});
const fail = (status, error) => json({ error }, status);

export default {
  async fetch(request, env) {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
    const { pathname } = new URL(request.url);
    try {
      if (request.method === 'GET' && pathname === '/v1/health') return json({ ok: true });
      if (request.method !== 'POST') return fail(404, '未知请求');
      switch (pathname) {
        case '/v1/register': return await register(request, env);
        case '/v1/login': return await login(request, env);
        case '/v1/logout': return await logout(request, env);
        case '/v1/sync': return await sync(request, env);
        default: return fail(404, '未知请求');
      }
    } catch (err) {
      if (err instanceof HttpError) return fail(err.status, err.message);
      console.error(err);
      return fail(500, '服务器出错，请稍后再试');
    }
  },
};

class HttpError extends Error {
  constructor(status, message) { super(message); this.status = status; }
}

async function readJSON(request) {
  const text = await request.text();
  if (text.length > MAX_BODY_BYTES) throw new HttpError(413, '数据太大');
  try { return JSON.parse(text || '{}'); } catch { throw new HttpError(400, '请求格式错误'); }
}

// —— accounts ——

function credentials(body) {
  const username = String(body.username ?? '').trim().toLowerCase();
  const password = String(body.password ?? '');
  if (!/^[\p{L}\p{N}_.-]{2,32}$/u.test(username)) throw new HttpError(400, '用户名需 2–32 个字符，只能用字母、数字、中文和 _ . -');
  if (password.length < 6 || password.length > 128) throw new HttpError(400, '密码至少 6 位');
  return { username, password };
}

async function register(request, env) {
  const { username, password } = credentials(await readJSON(request));
  const salt = randomToken(16);
  const hash = await hashPassword(password, salt);
  const inserted = await env.DB.prepare('INSERT OR IGNORE INTO users (username, salt, hash, created_at) VALUES (?, ?, ?, ?)')
    .bind(username, salt, hash, Date.now()).run();
  if (!inserted.meta.changes) throw new HttpError(409, '这个用户名已被注册');
  return json({ username, token: await issueToken(env, username) });
}

async function login(request, env) {
  const { username, password } = credentials(await readJSON(request));
  const user = await env.DB.prepare('SELECT salt, hash FROM users WHERE username = ?').bind(username).first();
  if (!user || !timingSafeEqual(await hashPassword(password, user.salt), user.hash)) throw new HttpError(401, '用户名或密码错误');
  return json({ username, token: await issueToken(env, username) });
}

async function logout(request, env) {
  const token = bearer(request);
  if (token) await env.DB.prepare('DELETE FROM tokens WHERE token_hash = ?').bind(await sha256(token)).run();
  return json({ ok: true });
}

async function issueToken(env, username) {
  const token = randomToken(32);
  await env.DB.prepare('INSERT INTO tokens (token_hash, username, created_at) VALUES (?, ?, ?)')
    .bind(await sha256(token), username, Date.now()).run();
  return token;
}

function bearer(request) {
  const match = /^Bearer\s+(\S+)$/.exec(request.headers.get('Authorization') || '');
  return match?.[1];
}

async function authenticate(request, env) {
  const token = bearer(request);
  const row = token && await env.DB.prepare('SELECT username FROM tokens WHERE token_hash = ?').bind(await sha256(token)).first();
  if (!row) throw new HttpError(401, '登录已失效，请重新登录');
  return row.username;
}

// —— sync ——

async function sync(request, env) {
  const username = await authenticate(request, env);
  const incoming = sanitizeDoc(await readJSON(request));
  const row = await env.DB.prepare('SELECT doc FROM docs WHERE username = ?').bind(username).first();
  const stored = row ? sanitizeDoc(JSON.parse(row.doc)) : emptyDoc();
  const merged = mergeDocs(stored, incoming, Date.now());
  const serialized = JSON.stringify(merged);
  if (serialized !== JSON.stringify(stored)) {
    await env.DB.prepare('INSERT INTO docs (username, doc, updated_at) VALUES (?, ?, ?) ON CONFLICT(username) DO UPDATE SET doc = excluded.doc, updated_at = excluded.updated_at')
      .bind(username, serialized, Date.now()).run();
  }
  return json(merged);
}

const emptyDoc = () => ({ v: 1, history: {}, favorites: {} });

function sanitizeDoc(doc) {
  return { v: 1, history: sanitizeMap(doc?.history, HISTORY_FIELDS), favorites: sanitizeMap(doc?.favorites, FAVORITE_FIELDS) };
}

function sanitizeMap(map, fields) {
  const out = {};
  if (!map || typeof map !== 'object' || Array.isArray(map)) return out;
  for (const [key, entry] of Object.entries(map)) {
    if (typeof key !== 'string' || !key || key.length > 200 || !entry || typeof entry !== 'object') continue;
    const updatedAt = Number(entry.updatedAt);
    if (!Number.isFinite(updatedAt) || updatedAt <= 0) continue;
    const clean = {};
    for (const field of fields) {
      const value = entry[field];
      if (value === undefined || value === null) continue;
      if (typeof value === 'string') clean[field] = value.slice(0, 1000);
      else if (typeof value === 'number' && Number.isFinite(value)) clean[field] = value;
      else if (typeof value === 'boolean') clean[field] = value;
    }
    clean.updatedAt = updatedAt;
    if (!clean.deleted) delete clean.deleted;
    out[key] = clean;
  }
  return out;
}

export function mergeDocs(a, b, now) {
  return {
    v: 1,
    history: mergeMap(a.history, b.history, now, MAX_HISTORY),
    favorites: mergeMap(a.favorites, b.favorites, now, MAX_FAVORITES),
  };
}

function mergeMap(a, b, now, limit) {
  const merged = { ...a };
  for (const [key, entry] of Object.entries(b)) {
    const current = merged[key];
    // Ties go to the deletion so a remove is never undone by a stale copy.
    if (!current || entry.updatedAt > current.updatedAt || (entry.updatedAt === current.updatedAt && entry.deleted)) merged[key] = entry;
  }
  const live = Object.entries(merged).filter(([, e]) => !e.deleted).sort((x, y) => y[1].updatedAt - x[1].updatedAt);
  const dead = Object.entries(merged).filter(([, e]) => e.deleted && now - e.updatedAt < TOMBSTONE_TTL_MS);
  return Object.fromEntries([...live.slice(0, limit), ...dead]);
}

// —— crypto ——

function randomToken(bytes) {
  const buf = crypto.getRandomValues(new Uint8Array(bytes));
  return btoa(String.fromCharCode(...buf)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

const hex = (buf) => [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, '0')).join('');

async function sha256(text) {
  return hex(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)));
}

async function hashPassword(password, salt) {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(password), 'PBKDF2', false, ['deriveBits']);
  const bits = await crypto.subtle.deriveBits(
    { name: 'PBKDF2', hash: 'SHA-256', salt: new TextEncoder().encode(salt), iterations: PBKDF2_ITERATIONS }, key, 256);
  return hex(bits);
}

function timingSafeEqual(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
