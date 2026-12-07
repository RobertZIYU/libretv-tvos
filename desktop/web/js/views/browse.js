// 片库 panel (shown on the search page when there's no query): a channel (电影/剧集/综艺/动画/纪录片)
// with 类型/地区/年代/平台 filters and sorting, as an endless poster grid. The 高清 toggle keeps only titles
// a source has in 1080P or better.
import { browse, CHANNELS, filterRows, SORTS } from '../catalog.js';
import { qualityLabel } from '../probe.js';
import { heightOf, isHighDefinition, knownHeight, saveQuality } from '../quality.js';
import { navigate } from '../router.js';
import { searchableSources } from '../sources.js';
import { emptyState, grid, h, icon } from '../ui.js';
import { doubanCard } from './home.js';

const PAGE = 30;
const HD_CONCURRENCY = 6;
export const BROWSE_KEYS = ['c', 'hd', 'genre', 'region', 'year', 'platform', 'sort', 'title'];

/** Returns {element, cleanup}. Filter changes replace the history entry, so Back leaves the page. */
export function browsePanel(params) {
  const c = CHANNELS[params.c] ? params.c : 'movie';
  const hd = params.hd === '1';
  const state = { c, sort: params.sort || 'T' };
  for (const k of BROWSE_KEYS) if (params[k] && !state[k]) state[k] = params[k];
  const query = state;
  const go = (patch) => {
    const next = { ...state, ...patch };
    for (const k of Object.keys(next)) if (!next[k]) delete next[k];
    delete next.title; // a home shelf's name no longer fits once the filters change
    navigate('search', next, { replace: true });
  };

  const chipRow = (label, values, key, selected, allLabel = '全部') => h('div', { class: 'filter-row' },
    h('span', { class: 'filter-label' }, label),
    h('div', { class: 'filter-chips' },
      allLabel ? h('button', { class: `chip${!selected ? ' active' : ''}`, type: 'button', onclick: () => go({ [key]: '' }) }, allLabel) : null,
      values.map(([value, text]) => h('button', { class: `chip${selected === value ? ' active' : ''}`, type: 'button', onclick: () => go({ [key]: value }) }, text))));

  const results = h('div', {});
  const status = h('div', { class: 'browse-status' });
  const sentinel = h('div', { class: 'browse-sentinel' });
  const footer = h('div', { class: 'browse-footer' });
  const rows = filterRows(c);
  const activeFilters = rows.filter(([key]) => state[key]);
  // Collapsed by default: one line with channels, sort and a 筛选 toggle; chosen filters show as removable chips.
  const expanded = localStorage.getItem('ltv.filtersOpen') === '1';
  const panel = h('div', { class: `filters${expanded ? '' : ' collapsed'}` },
    rows.map(([key, label, values]) => chipRow(label, values.map((v) => [v, v]), key, state[key])));
  const toggle = h('button', {
    class: `btn secondary small filter-toggle${expanded ? ' open' : ''}`, type: 'button',
    onclick: () => {
      const open = panel.classList.toggle('collapsed') === false;
      toggle.classList.toggle('open', open);
      localStorage.setItem('ltv.filtersOpen', open ? '1' : '0');
    },
  }, '筛选', activeFilters.length ? h('span', { class: 'count' }, activeFilters.length) : null, icon('right', 14));
  const element = h('section', { class: 'browse' },
    params.title ? h('h1', { class: 'browse-title' }, params.title) : null,
    h('div', { class: 'browse-bar' },
      // Switching channels keeps 高清 and the sort; other filters differ per channel.
      h('div', { class: 'segmented' }, Object.entries(CHANNELS).map(([key, ch]) =>
        h('button', { class: key === c ? 'active' : '', type: 'button', onclick: () => navigate('search', { c: key, ...(hd ? { hd: '1' } : {}), sort: state.sort }, { replace: true }) }, ch.name))),
      h('span', { class: 'p-flex' }),
      h('button', {
        class: `btn secondary small hd-toggle${hd ? ' active' : ''}`, type: 'button', 'aria-pressed': String(hd),
        title: '只看有 1080P 及以上片源的影片', onclick: () => go({ hd: hd ? '' : '1' }),
      }, '高清 1080P+'),
      h('div', { class: 'sort-links' }, SORTS.map(([value, text]) =>
        h('button', { class: state.sort === value ? 'active' : '', type: 'button', onclick: () => go({ sort: value }) }, text))),
      toggle),
    activeFilters.length ? h('div', { class: 'active-filters' }, activeFilters.map(([key, label]) =>
      h('button', { class: 'chip active removable', type: 'button', title: `去掉${label}筛选`, onclick: () => go({ [key]: '' }) }, state[key], icon('close', 12)))) : null,
    panel,
    status, results, footer, sentinel);

  let start = 0;
  let total = Infinity;
  let loading = false;
  let failed = false;
  let stopped = false;
  let checked = 0;
  let shown = 0;
  const seen = new Set();
  const cards = grid([]);
  const abort = new AbortController();

  const badgeFor = (height) => (height && isHighDefinition(height) ? qualityLabel(height) : null);

  function paintHDStatus() {
    if (!hd) return;
    const found = `已检查 ${checked} 部，${shown} 部有 1080P 及以上的片源`;
    status.textContent = !searchableSources().length ? '需要先在设置里启用点播源。'
      : loading ? `正在检测画质… ${found}` : checked ? `${found}。4K 会标在海报上。` : '只显示你的点播源里有 1080P 及以上片源的影片，4K 会标在海报上。';
  }

  /** Checks titles a few at a time and shows each 1080P one as soon as it's confirmed. */
  async function keepHighDefinition(candidates) {
    let added = 0;
    const queue = [...candidates];
    const worker = async () => {
      while (queue.length && !stopped) {
        const item = queue.shift();
        const height = await heightOf(item, abort.signal);
        if (stopped) return;
        checked += 1;
        if (isHighDefinition(height)) {
          if (!cards.isConnected) results.replaceChildren(cards);
          cards.append(doubanCard(item, badgeFor(height)));
          shown += 1;
          added += 1;
        }
        paintHDStatus();
      }
    };
    await Promise.all(Array.from({ length: HD_CONCURRENCY }, worker));
    saveQuality();
    return added;
  }

  async function more() {
    if (loading || failed || stopped || start >= total) return;
    loading = true;
    paintFooter();
    paintHDStatus();
    try {
      let added = 0;
      // 高清 keeps going (up to three pages) until a dozen new titles turned up.
      for (let round = 0; round < (hd ? 3 : 1) && start < total && !stopped; round += 1) {
        const page = await browse(query, start, PAGE);
        if (stopped) return;
        // Douban sometimes returns a few short of a full page mid-list; only an empty page means the end.
        total = page.fetched === 0 ? start : page.total || Infinity;
        start += PAGE;
        const fresh = page.items.filter((x) => !seen.has(x.id) && seen.add(x.id));
        if (hd) {
          added += await keepHighDefinition(fresh);
          if (added >= 12) break;
        } else {
          if (!cards.isConnected) results.replaceChildren(cards);
          cards.append(...fresh.map((item) => doubanCard(item, badgeFor(knownHeight(item)))));
          shown += fresh.length;
          status.textContent = '';
        }
      }
      if (!shown && start >= total) {
        results.replaceChildren(hd ? emptyState('search', '没有找到 1080P 片源', '你的点播源里暂时没有这类影片的高清版本，换个频道或筛选试试。') : emptyState('search', '没有符合条件的影片', '换个筛选条件试试。'));
      }
    } catch {
      failed = true;
      status.replaceChildren(h('span', {}, '加载失败（豆瓣可能限流了）'), ' ',
        h('button', { class: 'btn secondary small', type: 'button', onclick: () => { failed = false; more(); } }, '重试'));
    } finally {
      loading = false;
      paintFooter();
      paintHDStatus();
    }
    // Keep filling while the sentinel is still on screen; 高清 waits to be asked, each title costs several requests.
    if (!hd && !failed && !stopped && start < total && sentinel.getBoundingClientRect().top < innerHeight + 600) more();
  }

  // Placeholder posters while a page loads; a quiet end marker when Douban has no more.
  function paintFooter() {
    if (loading && hd) {
      footer.replaceChildren(h('p', { class: 'loading-more' }, h('span', { class: 'spinner' }), '正在检测画质…'));
    } else if (loading) {
      const skeletons = Array.from({ length: start ? 6 : 12 }, () => h('div', { class: 'card skeleton' }, h('div', { class: 'poster-art' }), h('span', { class: 'card-title' }, '\u00a0')));
      footer.replaceChildren(grid(skeletons), start ? h('p', { class: 'loading-more' }, h('span', { class: 'spinner' }), '正在加载更多…') : '');
    } else if (!failed && start >= total && shown) {
      footer.replaceChildren(h('p', { class: 'end-marker' }, `已经到底了 · 共 ${shown} 部`));
    } else if (hd && !failed && start < total) {
      footer.replaceChildren(h('p', { class: 'end-marker' }, h('button', { class: 'btn secondary', type: 'button', onclick: () => more() }, '继续查找更多高清影片')));
    } else footer.replaceChildren();
  }

  const observer = new IntersectionObserver((entries) => { if (entries[0].isIntersecting) more(); }, { rootMargin: '600px' });
  observer.observe(sentinel);
  more();
  requestAnimationFrame(() => element.querySelectorAll('.filters .filter-chips .chip.active').forEach((chip) => {
    const row = chip.parentElement;
    row.scrollLeft = chip.offsetLeft - row.clientWidth / 2;
  }));
  return { element, cleanup: () => { stopped = true; abort.abort(); observer.disconnect(); } };
}
