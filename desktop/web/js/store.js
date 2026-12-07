// Everything kept between visits, in localStorage: settings, watch history, favorites, source health.
import { normalize } from './titles.js';

const read = (key, fallback) => {
  try { return JSON.parse(localStorage.getItem(key)) ?? fallback; } catch { return fallback; }
};
const write = (key, value) => localStorage.setItem(key, JSON.stringify(value));

const KEYS = {
  settings: 'ltv.settings.v1',
  history: 'ltv.history.v1',
  favorites: 'ltv.favorites.v1',
  searches: 'ltv.searches.v1',
  disabled: 'ltv.disabledSources.v1',
  health: 'ltv.sourceHealth.v1',
  tombstones: 'ltv.syncTombstones.v1',
};

/** Tells sync.js that history or favorites changed on this device. */
const changed = () => window.dispatchEvent(new Event('ltv:localchange'));

/** When each title was removed, so syncing doesn't bring it back: { history: {titleKey: ms}, favorites: {…} }. */
export const tombstones = {
  get: () => ({ history: {}, favorites: {}, ...read(KEYS.tombstones, {}) }),
  mark(kind, titleKeys) {
    const all = tombstones.get();
    const now = Date.now();
    for (const key of titleKeys) all[kind][key] = now;
    write(KEYS.tombstones, all);
  },
};

/** Replaces history, favorites and tombstones with a merged sync result, without announcing a local change. */
export function storeSynced({ history: h, favorites: f, tombstones: t }) {
  write(KEYS.history, h);
  write(KEYS.favorites, f);
  write(KEYS.tombstones, t);
}

const DEFAULT_SETTINGS = { filterAdult: true, filterAds: true, autoplayNext: true };

export const settings = {
  get: () => ({ ...DEFAULT_SETTINGS, ...read(KEYS.settings, {}) }),
  set(patch) { write(KEYS.settings, { ...settings.get(), ...patch }); },
};

/** One entry per title, newest first; resuming works from whichever source it was watched on. */
export const history = {
  list: () => read(KEYS.history, []),
  find: (title) => history.list().find((r) => r.titleKey === normalize(title)),
  record(entry) {
    const titleKey = normalize(entry.title);
    const list = history.list().filter((r) => r.titleKey !== titleKey);
    list.unshift({ ...entry, titleKey, updatedAt: Date.now() });
    write(KEYS.history, list.slice(0, 100));
    changed();
  },
  remove(titleKey) {
    tombstones.mark('history', [titleKey]);
    write(KEYS.history, history.list().filter((r) => r.titleKey !== titleKey));
    changed();
  },
  clear() {
    tombstones.mark('history', history.list().map((r) => r.titleKey));
    write(KEYS.history, []);
    changed();
  },
};

export const favorites = {
  list: () => read(KEYS.favorites, []),
  has: (title) => favorites.list().some((f) => f.titleKey === normalize(title)),
  toggle(item) {
    const titleKey = normalize(item.title);
    const list = favorites.list();
    const removing = list.some((f) => f.titleKey === titleKey);
    if (removing) tombstones.mark('favorites', [titleKey]);
    const next = removing ? list.filter((f) => f.titleKey !== titleKey) : [{ ...item, titleKey, updatedAt: Date.now() }, ...list];
    write(KEYS.favorites, next);
    changed();
    return !removing;
  },
};

export const searches = {
  list: () => read(KEYS.searches, []),
  remember(q) { write(KEYS.searches, [q, ...searches.list().filter((s) => s !== q)].slice(0, 20)); },
  clear() { write(KEYS.searches, []); },
};

export const disabledSources = {
  has: (url) => read(KEYS.disabled, []).includes(url),
  toggle(url) {
    const list = read(KEYS.disabled, []);
    write(KEYS.disabled, list.includes(url) ? list.filter((u) => u !== url) : [...list, url]);
  },
};

const PAUSE_AFTER = 3;
const BASE_PAUSE_MS = 30 * 60 * 1000;
const MAX_PAUSE_MS = 24 * 3600 * 1000;

/** Sources that fail several searches in a row sit out a while (doubling, at most a day); one success restores them. */
export const sourceHealth = {
  pausedUntil: (url) => read(KEYS.health, {})[url]?.pausedUntil ?? 0,
  isPaused: (url) => sourceHealth.pausedUntil(url) > Date.now(),
  record(url, ok) {
    const all = read(KEYS.health, {});
    const h = all[url] || { failures: 0, pausedUntil: 0 };
    if (ok) {
      h.failures = 0;
      h.pausedUntil = 0;
    } else {
      h.failures += 1;
      if (h.failures >= PAUSE_AFTER) h.pausedUntil = Date.now() + Math.min(MAX_PAUSE_MS, BASE_PAUSE_MS * 2 ** (h.failures - PAUSE_AFTER));
    }
    all[url] = h;
    write(KEYS.health, all);
  },
  resume(url) {
    const all = read(KEYS.health, {});
    delete all[url];
    write(KEYS.health, all);
  },
  resumeAll() { write(KEYS.health, {}); },
};
