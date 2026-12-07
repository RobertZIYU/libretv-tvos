// Account sync with the LibreTV sync worker (sync/src/worker.js), shared with the iPhone and Apple TV apps.
// The whole local state is sent; the server merges it per title (newest change wins) and returns the result.
import { parse, refresh } from './router.js';
import { allSources, sourceByKey } from './sources.js';
import { favorites, history, storeSynced, tombstones } from './store.js';

const BUILT_IN_SERVER = '__LTV_SYNC_URL__';
const ACCOUNT_KEY = 'ltv.syncAccount.v1';
const CHANGE_DELAY_MS = 15000;
const POLL_MS = 120000;
const TOMBSTONE_TTL_MS = 90 * 24 * 3600 * 1000;
const MAX_HISTORY = 100;

const state = { syncing: false, lastSynced: null, error: null };
let scheduled = null;

/** `ltv.syncServer` in localStorage overrides the built-in server (for testing). */
export function syncServer() {
  const url = localStorage.getItem('ltv.syncServer') || BUILT_IN_SERVER;
  return /^https?:\/\//.test(url) ? url.replace(/\/+$/, '') : '';
}

export const account = () => {
  try { return JSON.parse(localStorage.getItem(ACCOUNT_KEY)); } catch { return null; }
};
export const syncState = () => ({ ...state });

const announce = () => window.dispatchEvent(new Event('ltv:syncstate'));

async function post(path, body, token) {
  const headers = { 'Content-Type': 'application/json' };
  if (token) headers.Authorization = `Bearer ${token}`;
  let res;
  try {
    res = await fetch(`${syncServer()}${path}`, { method: 'POST', headers, body: JSON.stringify(body) });
  } catch {
    throw new Error('连不上同步服务器，请检查网络');
  }
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const err = new Error(data.error || `同步失败（${res.status}）`);
    err.unauthorized = res.status === 401 && !!token;
    throw err;
  }
  return data;
}

export async function login(username, password, register) {
  const session = await post(register ? '/v1/register' : '/v1/login', { username, password });
  localStorage.setItem(ACCOUNT_KEY, JSON.stringify(session));
  state.error = null;
  await syncNow();
}

/** Signs out this device; its local history and favorites stay. */
export async function logout() {
  const session = account();
  localStorage.removeItem(ACCOUNT_KEY);
  clearTimeout(scheduled);
  scheduled = null;
  Object.assign(state, { lastSynced: null, error: null });
  announce();
  if (session) post('/v1/logout', {}, session.token).catch(() => {});
}

export async function syncNow() {
  const session = account();
  if (!syncServer() || !session || state.syncing) return;
  clearTimeout(scheduled);
  scheduled = null;
  state.syncing = true;
  announce();
  try {
    const merged = await post('/v1/sync', buildDoc(), session.token);
    if (applyDoc(merged)) {
      const { name } = parse();
      if (['home', 'history', 'favorites'].includes(name) && !document.body.classList.contains('playing')) refresh();
    }
    Object.assign(state, { lastSynced: Date.now(), error: null });
  } catch (err) {
    state.error = err.message;
    if (err.unauthorized) await logout();
    state.error = err.message;
  } finally {
    state.syncing = false;
    announce();
  }
}

const sourceURL = (r) => r.sourceURL || sourceByKey(r.sourceKey)?.url;

function buildDoc() {
  const doc = { v: 1, history: {}, favorites: {} };
  for (const r of history.list()) {
    doc.history[r.titleKey] = {
      title: r.title, year: r.year, pic: r.pic, typeName: r.typeName,
      sourceName: r.sourceName, sourceURL: sourceURL(r), sourceKey: r.sourceKey, vodId: r.vodId,
      episodeIndex: r.episodeIndex, episodeName: r.episodeName, episodeCount: r.episodeCount,
      position: r.position, duration: Number.isFinite(r.duration) ? r.duration : undefined, updatedAt: r.updatedAt,
    };
  }
  for (const f of favorites.list()) {
    doc.favorites[f.titleKey] = { title: f.title, year: f.year, pic: f.pic, typeName: f.typeName, updatedAt: f.updatedAt || f.addedAt || 1 };
  }
  const dead = tombstones.get();
  const cutoff = Date.now() - TOMBSTONE_TTL_MS;
  for (const kind of ['history', 'favorites']) {
    for (const [key, at] of Object.entries(dead[kind])) {
      if (at > cutoff && !doc[kind][key]) doc[kind][key] = { updatedAt: at, deleted: true };
    }
  }
  return doc;
}

/** Merges the server's document into local storage; returns whether anything changed. */
function applyDoc(doc) {
  const dead = tombstones.get();
  const toHistory = (key, e) => {
    const source = allSources().find((s) => s.url === e.sourceURL) || allSources().find((s) => s.name === e.sourceName);
    return {
      title: e.title, year: e.year, pic: e.pic, typeName: e.typeName,
      sourceKey: source?.key || e.sourceKey, sourceURL: e.sourceURL, vodId: e.vodId, sourceName: source?.name || e.sourceName,
      episodeIndex: e.episodeIndex ?? 0, episodeCount: e.episodeCount, episodeName: e.episodeName,
      position: e.position ?? 0, duration: e.duration ?? 0, titleKey: key, updatedAt: e.updatedAt,
    };
  };
  const toFavorite = (key, e) => ({ title: e.title, year: e.year, pic: e.pic, typeName: e.typeName, titleKey: key, updatedAt: e.updatedAt });

  const mergeKind = (kind, localList, convert) => {
    const byKey = new Map(localList.map((x) => [x.titleKey, x]));
    for (const [key, e] of Object.entries(doc?.[kind] || {})) {
      const local = byKey.get(key);
      if (local && (local.updatedAt || local.addedAt || 0) >= e.updatedAt) continue;
      if ((dead[kind][key] || 0) >= e.updatedAt) continue;
      if (e.deleted) {
        byKey.delete(key);
        dead[kind][key] = e.updatedAt;
      } else if (e.title) {
        byKey.set(key, convert(key, e));
      }
    }
    return [...byKey.values()].sort((a, b) => (b.updatedAt || b.addedAt || 0) - (a.updatedAt || a.addedAt || 0));
  };

  const before = JSON.stringify([history.list(), favorites.list(), tombstones.get()]);
  const next = {
    history: mergeKind('history', history.list(), toHistory).slice(0, MAX_HISTORY),
    favorites: mergeKind('favorites', favorites.list(), toFavorite),
    tombstones: dead,
  };
  if (JSON.stringify([next.history, next.favorites, next.tombstones]) === before) return false;
  storeSynced(next);
  return true;
}

/** Syncs now, a little after local changes, when the window comes back, and every couple of minutes while visible. */
export function startSync() {
  if (!syncServer()) return;
  window.addEventListener('ltv:localchange', () => {
    if (account() && !scheduled) scheduled = setTimeout(syncNow, CHANGE_DELAY_MS);
  });
  document.addEventListener('visibilitychange', () => { if (!document.hidden) syncNow(); });
  setInterval(() => { if (!document.hidden) syncNow(); }, POLL_MS);
  syncNow();
}
