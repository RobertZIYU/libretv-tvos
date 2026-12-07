// The bundled LibreTV server's HTTP API (search, details, Douban, quality probe, media proxy).

export class ApiError extends Error {}

/** Media, playlists and images routed through the server: it rewrites playlists and adds Douban's Referer. */
export const proxied = (url) => `/api/proxy?url=${encodeURIComponent(url)}`;

function handleAuth(res) {
  if (res.status === 401) {
    // Session cookie expired: the login page signs in again and comes back here.
    location.replace(`/autologin.html?next=${encodeURIComponent(location.pathname + location.hash)}`);
    throw new ApiError('需要登录');
  }
}

async function json(url, init) {
  let res;
  try {
    res = await fetch(url, init);
  } catch (err) {
    if (err.name === 'AbortError') throw err;
    throw new ApiError('网络请求失败');
  }
  handleAuth(res);
  if (!res.ok) {
    let message = `请求失败 (${res.status})`;
    try { message = (await res.json()).error || message; } catch { /* not JSON */ }
    throw new ApiError(message);
  }
  return res.json();
}

async function ndjson(res, onEvent) {
  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  let buffer = '';
  const emit = (line) => {
    if (!line.trim()) return;
    try { onEvent(JSON.parse(line)); } catch { /* skip a bad line */ }
  };
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    buffer += decoder.decode(value, { stream: true });
    let i;
    while ((i = buffer.indexOf('\n')) >= 0) {
      emit(buffer.slice(0, i));
      buffer = buffer.slice(i + 1);
    }
  }
  emit(buffer + decoder.decode());
}

export const api = {
  status: () => json('/api/status'),

  /** Streams one outcome per source ({sourceKey, ok, list, error, ms}) as each answers. */
  async search(wd, sources, filterAdult, onSource, signal) {
    const res = await fetch('/api/search?stream=1', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ wd, sources, filterAdult }),
      signal,
    });
    handleAuth(res);
    if (!res.ok || !res.body) throw new ApiError(`搜索失败 (${res.status})`);
    await ndjson(res, (event) => { if (event.type === 'source') onSource(event); });
  },

  /** {episodes: [url], videoInfo: {title, cover, desc, year, area, typeName, director, actor, remarks}} */
  detail(vodId, source, signal) {
    const params = new URLSearchParams({ id: vodId, source: JSON.stringify(source) });
    return json(`/api/detail?${params}`, { signal });
  },

  async douban(type, tag, pageStart = 0, pageSize = 24) {
    const params = new URLSearchParams({ type, tag, pageStart, pageSize });
    return (await json(`/api/douban?${params}`)).items || [];
  },

  /** Douban's own JSON endpoints, through the proxy (they need its Referer). */
  doubanJSON: (url) => json(proxied(url)),

  /** Resolution per {source, id}: streams {sourceKey, vodId, height?, error?}. */
  async quality(items, onResult, signal) {
    const res = await fetch('/api/quality?stream=1', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ items }),
      signal,
    });
    handleAuth(res);
    if (!res.ok || !res.body) return;
    await ndjson(res, (event) => { if (!event.ping) onResult(event); });
  },
};
