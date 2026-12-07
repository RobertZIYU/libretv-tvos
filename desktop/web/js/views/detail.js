// 影片详情: every source is probed as it is found; playable ones are listed best resolution then fastest,
// the top one is the default, unplayable ones are hidden. Below: episodes, 系列 and 同类影片.
import { api } from '../api.js';
import { doubanCard } from './home.js';
import { openPlayer } from '../player.js';
import { probe, qualityLabel, qualityTier, sourceConfig } from '../probe.js';
import { navigate } from '../router.js';
import { searchAll } from '../sources.js';
import { favorites, history } from '../store.js';
import { episodeLabel, group, hitId, normalize, seriesBase, seriesEntries } from '../titles.js';
import { clock, emptyState, h, icon, imageURL, poster, posterCard, shelf, toast } from '../ui.js';

const groups = new Map();
const keyOf = (title, year) => `${normalize(title)}|${year || ''}`;

/** Lets a search result open its detail page without searching again. */
export function cacheDetail(g) {
  groups.set(keyOf(g.title, g.year), g);
}

const PROBE_CONCURRENCY = 6;

/** Source synopses often carry HTML (<p>, &nbsp;). */
const plainText = (html) => (html ? new DOMParser().parseFromString(html, 'text/html').body.textContent.replace(/\s+/g, ' ').trim() : '');

export function renderDetail(view, params) {
  const title = params.title || '';
  const yearParam = params.year || null;
  const target = normalize(title);
  const controller = new AbortController();
  const { signal } = controller;
  const cached = groups.get(keyOf(title, yearParam)) || groups.get(keyOf(title, null));

  const s = {
    hits: [],
    probes: new Map(),   // hitId → {state: 'pending'|'ok'|'fail', latency}
    heights: new Map(),  // hitId → pixel height
    details: new Map(),  // hitId → detail
    selectedId: null,
    userPicked: false,
    showFailed: false,
    finding: !cached,    // initial search running
    searchingMore: false,
    searchedMore: false,
    pic: cached?.pic,
    year: cached?.year || yearParam,
    typeName: cached?.typeName,
  };

  // —— layout ——
  const backdrop = h('div', { class: 'detail-backdrop' });
  const art = h('div', { class: 'detail-poster' });
  const info = h('div', { class: 'detail-info' });
  const sources = h('section', { class: 'detail-section' });
  const episodes = h('section', { class: 'detail-section' });
  const related = h('div', { class: 'detail-related' });
  view.append(backdrop, h('div', { class: 'detail page-pad' },
    h('div', { class: 'detail-hero' }, art, info), sources, episodes, related));

  // —— derived ——
  const probeOf = (hit) => s.probes.get(hitId(hit));
  const playable = () => s.hits.filter((x) => probeOf(x)?.state === 'ok').sort((a, b) => {
    const ta = qualityTier(s.heights.get(hitId(a)) || 0), tb = qualityTier(s.heights.get(hitId(b)) || 0);
    return ta !== tb ? tb - ta : probeOf(a).latency - probeOf(b).latency;
  });
  const pending = () => s.hits.filter((x) => !probeOf(x) || probeOf(x).state === 'pending');
  const failed = () => s.hits.filter((x) => probeOf(x)?.state === 'fail');
  const listed = () => [...playable(), ...pending(), ...(s.showFailed ? failed() : [])];
  const selected = () => s.hits.find((x) => hitId(x) === s.selectedId);
  const selectedDetail = () => s.details.get(s.selectedId);
  const anyDetail = () => selectedDetail() || [...s.details.values()].find(Boolean);
  const record = () => history.find(title);

  // —— painting ——
  function paintHero() {
    const d = anyDetail()?.videoInfo || {};
    const hit = selected();
    const pic = s.pic || d.cover || hit?.pic;
    art.replaceChildren(poster(pic, title));
    backdrop.style.backgroundImage = pic ? `url("${imageURL(pic)}")` : '';
    const meta = [d.year || s.year || hit?.year, d.area || hit?.area, d.typeName || s.typeName || hit?.typeName, d.remarks || hit?.remarks].filter(Boolean);
    const desc = plainText(d.desc);
    info.replaceChildren(...[
      h('h1', {}, d.title && normalize(d.title) === target ? d.title : title),
      meta.length ? h('p', { class: 'meta' }, meta.join(' · ')) : null,
      d.director ? h('p', { class: 'credit' }, h('b', {}, '导演：'), d.director) : null,
      d.actor ? h('p', { class: 'credit clamp2' }, h('b', {}, '主演：'), d.actor) : null,
      actions(),
      desc ? h('p', { class: 'desc clamp4', title: desc, onclick: (e) => e.currentTarget.classList.toggle('clamp4') }, desc) : null,
    ].filter(Boolean));
  }

  function actions() {
    const d = selectedDetail();
    const eps = d?.episodes || [];
    const r = record();
    let play;
    const selectedFailed = probeOf(selected() || {})?.state === 'fail' && !s.userPicked;
    if (eps.length && !selectedFailed) {
      const resume = r && r.episodeIndex < eps.length;
      const label = resume ? `继续 ${eps.length > 1 ? episodeLabel(r.episodeIndex, eps.length) : ''} ${clock(r.position)}`.replace(/\s+/g, ' ').trim()
        : eps.length > 1 ? '播放 第1集' : '播放';
      play = h('button', { class: 'btn primary large', type: 'button', onclick: () => resume ? startPlayback(r.episodeIndex, r.position) : startPlayback(0, 0) }, icon('play'), label);
    } else if (s.finding || pending().length || s.searchingMore) {
      play = h('button', { class: 'btn primary large', type: 'button', disabled: true }, h('span', { class: 'spinner dark' }), s.finding ? '正在查找片源…' : '正在检测片源…');
    } else {
      play = h('button', { class: 'btn primary large', type: 'button', disabled: true }, s.hits.length ? '当前网络下没有可播放的来源' : '暂无来源');
    }
    const fav = favorites.has(title);
    const favBtn = h('button', {
      class: 'btn secondary large', type: 'button',
      onclick: () => {
        const on = favorites.toggle({ title, year: s.year, pic: s.pic || anyDetail()?.videoInfo?.cover || selected()?.pic, typeName: s.typeName || selected()?.typeName });
        toast(on ? '已收藏' : '已取消收藏');
        paintHero();
      },
    }, icon(fav ? 'heartFill' : 'heart'), fav ? '已收藏' : '收藏');
    const more = h('button', { class: 'btn secondary large', type: 'button', disabled: s.searchingMore, onclick: () => findMore() },
      s.searchingMore ? h('span', { class: 'spinner' }) : icon('refresh'), s.searchingMore ? '正在查找…' : '查找更多来源');
    return h('div', { class: 'actions' }, play, favBtn, more);
  }

  function status(hit) {
    const p = probeOf(hit);
    if (!p || p.state === 'pending') return '检测中…';
    if (p.state === 'fail') return '无法播放';
    return [qualityLabel(s.heights.get(hitId(hit))) || '可播放', `${p.latency.toFixed(1)} 秒`, hit.remarks].filter(Boolean).join(' · ');
  }

  function paintSources() {
    if (!s.hits.length) {
      sources.replaceChildren(s.finding ? h('p', { class: 'muted' }, h('span', { class: 'spinner' }), ' 正在所有点播源里查找「', title, '」…')
        : s.searchError ? emptyState('alert', '搜索失败', s.searchError, h('button', { class: 'btn secondary', type: 'button', onclick: () => location.reload() }, '重试'))
        : emptyState('search', '没有找到片源', `所有点播源里都没有「${title}」。`, h('button', { class: 'btn secondary', type: 'button', onclick: () => navigate('search', { q: title }) }, '去搜索页看看相近的结果')));
      return;
    }
    const checking = pending().length > 0;
    const hidden = failed().length;
    sources.replaceChildren(
      h('header', {}, h('h2', {}, `来源（可播放 ${playable().length} / 共 ${s.hits.length}）`),
        checking ? h('span', { class: 'muted' }, h('span', { class: 'spinner' }), ' 正在检测…') : null),
      h('div', { class: 'source-row' },
        listed().map((hit) => h('button', {
          class: `source${hitId(hit) === s.selectedId ? ' selected' : ''}${probeOf(hit)?.state === 'fail' ? ' failed' : ''}`, type: 'button',
          onclick: () => { s.userPicked = true; select(hit); },
        }, h('span', { class: 'source-name' }, hitId(hit) === s.selectedId ? icon('check', 16) : null, hit.sourceName), h('span', { class: 'source-status' }, status(hit)))),
        hidden ? h('button', { class: 'source toggle', type: 'button', onclick: () => { s.showFailed = !s.showFailed; paintSources(); } },
          s.showFailed ? '隐藏无法播放的来源' : `${hidden} 个来源无法播放，已隐藏`) : null));
  }

  function paintEpisodes() {
    const eps = selectedDetail()?.episodes || [];
    if (eps.length <= 1) { episodes.replaceChildren(); return; }
    const r = record();
    episodes.replaceChildren(
      h('header', {}, h('h2', {}, `选集（${eps.length}）`)),
      h('div', { class: 'episode-grid' }, eps.map((_, i) => h('button', {
        class: `episode${r?.episodeIndex === i ? ' current' : ''}`, type: 'button',
        onclick: () => startPlayback(i, r?.episodeIndex === i ? r.position : 0),
      }, episodeLabel(i, eps.length)))));
  }

  const paint = () => { if (view.isConnected) { paintHero(); paintSources(); paintEpisodes(); } };

  // —— selection & playback ——
  async function select(hit) {
    s.selectedId = hitId(hit);
    paint();
    if (!s.details.get(s.selectedId)) {
      try {
        s.details.set(hitId(hit), await api.detail(hit.vodId, sourceConfig(hit), signal));
      } catch (err) {
        if (err.name !== 'AbortError') toast(`${hit.sourceName}：${err.message}`);
      }
      paint();
    }
  }

  /** Until the user picks one: the source they watched last if it plays, else the top of the list. */
  function selectBest() {
    if (s.userPicked) return;
    const list = playable();
    const r = record();
    const best = (r && list.find((x) => x.sourceKey === r.sourceKey && x.vodId === r.vodId)) || list[0];
    if (best && hitId(best) !== s.selectedId) select(best);
  }

  function startPlayback(episodeIndex, position) {
    const first = selected();
    if (!first) return;
    const rest = [...listed(), ...failed()].filter((x, i, all) => hitId(x) !== hitId(first) && all.indexOf(x) === i);
    openPlayer({
      title, year: s.year, typeName: s.typeName,
      pic: s.pic || anyDetail()?.videoInfo?.cover || first.pic,
      candidates: [first, ...rest],
      details: s.details,
      episodeIndex, position,
      onClose: paint,
    });
  }

  // —— finding & probing sources ——
  const queue = [];
  let running = 0;
  let qualityBatch = [];
  let qualityTimer = null;

  function addHits(list) {
    const known = new Set(s.hits.map(hitId));
    const fresh = list.filter((x) => !known.has(hitId(x)) && known.add(hitId(x)));
    if (!fresh.length) return;
    s.hits.push(...fresh);
    s.pic ||= fresh.find((x) => x.pic)?.pic;
    s.typeName ||= fresh.find((x) => x.typeName)?.typeName;
    if (!s.selectedId) s.selectedId = hitId(fresh[0]);
    for (const hit of fresh) {
      s.probes.set(hitId(hit), { state: 'pending' });
      queue.push(hit);
    }
    qualityBatch.push(...fresh);
    clearTimeout(qualityTimer);
    qualityTimer = setTimeout(measureQuality, 300);
    pump();
    paint();
  }

  function pump() {
    while (running < PROBE_CONCURRENCY && queue.length && !signal.aborted) {
      const hit = queue.shift();
      running += 1;
      probe(hit, { signal }).then((result) => {
        running -= 1;
        if (signal.aborted) return;
        s.probes.set(hitId(hit), { state: result.playable ? 'ok' : 'fail', latency: result.latency });
        if (result.detail) s.details.set(hitId(hit), result.detail);
        selectBest();
        paint();
        pump();
        if (!running && !queue.length) settled();
      });
    }
  }

  function measureQuality() {
    const batch = qualityBatch.splice(0);
    if (!batch.length) return;
    api.quality(batch.map((x) => ({ source: sourceConfig(x), id: x.vodId })), (r) => {
      const hit = batch.find((x) => x.sourceKey === r.sourceKey && x.vodId === r.vodId);
      if (hit && r.height) { s.heights.set(hitId(hit), r.height); selectBest(); paint(); }
    }, signal).catch(() => {});
  }

  /** Nothing playable once everything is checked: search every source, paused ones too. */
  function settled() {
    if (!s.finding && !playable().length && !s.searchedMore) findMore(true);
  }

  async function findMore(automatic = false) {
    if (s.searchingMore) return;
    s.searchingMore = true;
    s.searchedMore = true;
    paint();
    const before = s.hits.length;
    try {
      await searchAll(title, (hits) => addHits(hits.filter((x) => normalize(x.name) === target)), { signal, includePaused: true });
    } catch { /* aborted */ }
    s.searchingMore = false;
    if (signal.aborted) return;
    if (!automatic) toast(s.hits.length > before ? `找到 ${s.hits.length - before} 个新来源` : '没有找到更多来源');
    paint();
  }

  async function initialSearch(attempt = 1) {
    try {
      await searchAll(title, (hits) => addHits(hits.filter((x) => normalize(x.name) === target && (!yearParam || !x.year || x.year === yearParam))), { signal });
    } catch (err) {
      if (err.name !== 'AbortError') {
        console.warn('[LibreTV] search failed', err);
        if (attempt === 1) return setTimeout(() => initialSearch(2), 1000);
        s.searchError = err.message;
      }
    }
    s.finding = false;
    if (signal.aborted) return;
    paint();
    if (!running && !queue.length) settled();
  }

  // —— related shelves ——
  async function loadSeries() {
    const base = seriesBase(title);
    const hits = [];
    try { await searchAll(base, (list) => hits.push(...list), { signal }); } catch { return; }
    const entries = seriesEntries(group(hits, base), title);
    if (!entries.length || signal.aborted) return;
    related.prepend(shelf(`系列（${entries.length}）`, entries.map((g) => posterCard({
      title: g.title, pic: g.pic,
      subtitle: [g.year, g.hits.find((x) => x.remarks)?.remarks].filter(Boolean).join(' · '),
      badge: g.hits.length > 1 ? `${g.hits.length} 个来源` : null,
      onClick: () => { cacheDetail(g); navigate('detail', { title: g.title, ...(g.year ? { year: g.year } : {}) }); },
    }))));
  }

  async function loadSimilar(attempt = 1) {
    try {
      const suggestions = await api.doubanJSON(`https://movie.douban.com/j/subject_suggest?q=${encodeURIComponent(title)}`);
      const match = suggestions.find((x) => normalize(x.title) === target && (!s.year || x.year === s.year)) || suggestions.find((x) => normalize(x.title) === target);
      if (!match || signal.aborted) return;
      const recs = await api.doubanJSON(`https://m.douban.com/rexxar/api/v2/movie/${match.id}/recommendations?count=12`);
      const items = (Array.isArray(recs) ? recs : []).map((x) => ({
        id: x.id, title: x.title, cover: x.pic?.normal || x.pic?.large, rating: x.rating?.value ? x.rating.value.toFixed(1) : null,
      })).filter((x) => x.title);
      if (items.length && !signal.aborted) related.append(shelf('同类影片', items.map(doubanCard)));
    } catch {
      // Douban rate-limits now and then: one retry, then no shelf.
      if (attempt === 1 && !signal.aborted) setTimeout(() => loadSimilar(2), 2000);
    }
  }

  paint();
  if (cached) addHits(cached.hits);
  else initialSearch();
  loadSeries();
  loadSimilar();
  return () => controller.abort();
}
