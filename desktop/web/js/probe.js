// Checks a search hit the way the player will use it: details, playlist, then the first video segment, all via the proxy.
import { api, proxied } from './api.js';
import { stripAdGroups } from './ad-filter.js';
import { sourceByKey } from './sources.js';

const firstURI = (playlist) => playlist.split(/\r?\n/).map((l) => l.trim()).find((l) => l && !l.startsWith('#'));

async function fetchText(url, signal) {
  const res = await fetch(url, { signal });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.text();
}

/** The proxied playlist URL the player loads for an episode. */
export const playableURL = (episodeURL) => (/\.m3u8($|[?#])/i.test(episodeURL) ? proxied(episodeURL) : episodeURL);

export function sourceConfig(hit) {
  return sourceByKey(hit.sourceKey) || { key: hit.sourceKey, name: hit.sourceName, url: hit.sourceUrl };
}

/** Resolves {playable, latency, detail}; never rejects. */
export async function probe(hit, { timeoutMs = 10000, signal } = {}) {
  const started = performance.now();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  signal?.addEventListener('abort', () => controller.abort());
  let detail = null;
  try {
    detail = await api.detail(hit.vodId, sourceConfig(hit), controller.signal);
    const first = detail.episodes?.[0];
    if (!first) throw new Error('无剧集');
    if (/\.m3u8($|[?#])/i.test(first)) {
      // The proxy rewrites every URI in the playlist to go through it, so they are fetchable as-is.
      let playlist = await fetchText(proxied(first), controller.signal);
      if (playlist.includes('#EXT-X-STREAM-INF')) playlist = await fetchText(firstURI(playlist), controller.signal);
      const segment = firstURI(stripAdGroups(playlist));
      if (!segment) throw new Error('空播放列表');
      const res = await fetch(segment, { headers: { Range: 'bytes=0-1023' }, signal: controller.signal });
      if (!res.ok) throw new Error(`分片 HTTP ${res.status}`);
      await res.arrayBuffer();
    }
    return { playable: true, latency: (performance.now() - started) / 1000, detail };
  } catch {
    return { playable: false, latency: (performance.now() - started) / 1000, detail };
  } finally {
    clearTimeout(timer);
  }
}

/** 「4K」「1080P」… for a pixel height. */
export function qualityLabel(height) {
  if (!height) return null;
  if (height >= 2000) return '4K';
  if (height >= 1000) return '1080P';
  if (height >= 700) return '720P';
  if (height >= 460) return '480P';
  return `${height}P`;
}

export const qualityTier = (height) => (height >= 2000 ? 4 : height >= 1000 ? 3 : height >= 700 ? 2 : 1);
