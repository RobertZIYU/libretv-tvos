// What resolution the user's sources have a Douban title in: search a few sources, then probe the matching
// streams (sources don't label quality). Results are remembered so the 高清 category fills instantly later.
import { api } from './api.js';
import { sourceConfig } from './probe.js';
import { searchableSources } from './sources.js';
import { settings } from './store.js';
import { normalize } from './titles.js';

const KEY = 'ltv.qualityIndex.v1';
const DAY = 86400000;
const SOURCES_PER_TITLE = 6;
const PROBES_PER_TITLE = 3;

const SCORES_KEY = 'ltv.qualityIndex.sources.v1';

let entries = {};
try { entries = JSON.parse(localStorage.getItem(KEY)) || {}; } catch { /* start empty */ }
let unsaved = 0;

// How well each source has served these checks, so later titles ask the sources that work from here first.
// A week on, blocked sources may work again (or the user is on another network): start afresh.
let sourceScores = { scores: {}, since: Date.now() };
try {
  const stored = JSON.parse(localStorage.getItem(SCORES_KEY));
  if (stored && Date.now() - stored.since < 7 * DAY) sourceScores = stored;
} catch { /* start fresh */ }

const score = (url) => sourceScores.scores[url] || 0;
function adjust(url, delta) {
  sourceScores.scores[url] = Math.min(30, Math.max(-5, score(url) + delta));
}

/** Best-scoring sources first; untried ones (score 0) come before ones that keep failing, list order breaks ties. */
function ranked(sources) {
  return sources.map((s, i) => [s, i]).sort((a, b) => score(b[0].url) - score(a[0].url) || a[1] - b[1]).map(([s]) => s).slice(0, SOURCES_PER_TITLE);
}

const keyOf = (item) => `${normalize(item.title)}|${item.year || ''}`;

/** 1080P and up counts as high definition (some 1080P encodes are a little short, e.g. 1040 lines). */
export const isHighDefinition = (height) => height >= 1000;

/** A remembered result still worth trusting: finds last a week, misses two days (sources add titles often). */
export function knownHeight(item) {
  const entry = entries[keyOf(item)];
  if (!entry) return null;
  return Date.now() - entry.t < (entry.h > 0 ? 7 : 2) * DAY ? entry.h : null;
}

export function saveQuality() {
  unsaved = 0;
  const cutoff = Date.now() - 30 * DAY;
  for (const [k, v] of Object.entries(entries)) if (v.t < cutoff) delete entries[k];
  try {
    localStorage.setItem(KEY, JSON.stringify(entries));
    localStorage.setItem(SCORES_KEY, JSON.stringify(sourceScores));
  } catch { /* storage full: keep in memory */ }
}

/** Same normalized title; when both sides know the year it must agree within one (release vs. upload year). */
function matches(hit, item) {
  if (normalize(hit.name) !== normalize(item.title)) return false;
  const wanted = parseInt(item.year, 10);
  const actual = parseInt(hit.year, 10);
  return !(wanted > 1900 && actual > 1900) || Math.abs(actual - wanted) <= 1;
}

const inFlight = new Map();

/** Best vertical resolution any of the first few sources plays the title in; 0 when none could. */
export function heightOf(item, signal) {
  const known = knownHeight(item);
  if (known !== null) return Promise.resolve(known);
  const key = keyOf(item);
  if (!inFlight.has(key)) {
    inFlight.set(key, measure(item, signal).then(({ h, trusted }) => {
      // A miss while some source failed may just mean the wrong sources were asked: don't remember it.
      if (!signal?.aborted && trusted) {
        entries[key] = { h, t: Date.now() };
        if (++unsaved >= 10) saveQuality();
      }
      return h;
    }).finally(() => inFlight.delete(key)));
  }
  return inFlight.get(key);
}

/** Failing costs a source score, a playable stream earns, a 1080P one earns more. */
async function measure(item, signal) {
  const sources = ranked(searchableSources());
  if (!sources.length) return { h: 0, trusted: false };
  let anyFailed = false;
  const hits = [];
  const failed = new Set();
  try {
    await api.search(item.title, sources, settings.get().filterAdult, (o) => {
      if (o.ok) hits.push(...(o.list || []));
      else failed.add(o.sourceKey);
    }, signal);
  } catch {
    return { h: 0, trusted: false };
  }
  if (signal?.aborted) return { h: 0, trusted: false };
  anyFailed = failed.size > 0;
  const picks = [];
  for (const s of sources) {
    const hit = hits.find((x) => x.sourceKey === s.key && matches(x, item));
    if (hit) picks.push(hit);
    else adjust(s.url, failed.has(s.key) ? -1 : -0.25);
  }
  if (!picks.length) return { h: 0, trusted: !anyFailed };
  const chosen = picks.slice(0, PROBES_PER_TITLE);
  let best = 0;
  try {
    await api.quality(chosen.map((x) => ({ source: sourceConfig(x), id: x.vodId })), (r) => {
      const url = sourceConfig({ sourceKey: r.sourceKey }).url;
      if (r.height) {
        best = Math.max(best, r.height);
        adjust(url, isHighDefinition(r.height) ? 2 : 1);
      } else {
        adjust(url, -1);
        anyFailed = true;
      }
    }, signal);
  } catch {
    anyFailed = true;
  }
  return { h: best, trusted: best > 0 || !anyFailed };
}
