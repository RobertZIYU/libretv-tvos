// The source list (from the server's sources.json) and searches across it.
import { api } from './api.js';
import { disabledSources, settings, sourceHealth } from './store.js';

let all = [];

export async function loadSources() {
  all = (await api.status()).defaultSources || [];
  return all;
}

export const allSources = () => all;
export const sourceByKey = (key) => all.find((s) => s.key === key);

export function enabledSources() {
  const { filterAdult } = settings.get();
  return all.filter((s) => !disabledSources.has(s.url) && !(filterAdult && s.isAdult));
}

/** Enabled sources that are not sitting out after repeated failures. */
export const searchableSources = () => enabledSources().filter((s) => !sourceHealth.isPaused(s.url));
export const pausedSources = () => enabledSources().filter((s) => sourceHealth.isPaused(s.url));

/**
 * Searches searchable sources (all enabled ones with includePaused), recording each source's outcome.
 * onSource gets (hits, outcome) as each source answers; resolves when all have.
 */
export async function searchAll(query, onSource, { signal, includePaused = false } = {}) {
  const sources = includePaused ? enabledSources() : searchableSources();
  if (!sources.length) return;
  await api.search(query, sources, settings.get().filterAdult, (outcome) => {
    const source = sourceByKey(outcome.sourceKey);
    if (source && !signal?.aborted) sourceHealth.record(source.url, outcome.ok);
    onSource(outcome.list || [], outcome);
  }, signal);
}
