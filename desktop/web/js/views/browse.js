// 片库 panel (shown on the search page when there's no query): a channel (电影/剧集/综艺/动画/纪录片)
// with 类型/地区/年代/平台 filters and sorting, as an endless poster grid.
import { browse, CHANNELS, filterRows, SORTS } from '../catalog.js';
import { navigate } from '../router.js';
import { emptyState, grid, h, icon } from '../ui.js';
import { doubanCard } from './home.js';

const PAGE = 30;
export const BROWSE_KEYS = ['c', 'genre', 'region', 'year', 'platform', 'sort', 'title'];

/** Returns {element, cleanup}. Filter changes replace the history entry, so Back leaves the page. */
export function browsePanel(params) {
  const c = CHANNELS[params.c] ? params.c : 'movie';
  const state = { c, sort: params.sort || 'T' };
  for (const k of BROWSE_KEYS) if (params[k] && !state[k]) state[k] = params[k];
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
      h('div', { class: 'segmented' }, Object.entries(CHANNELS).map(([key, ch]) =>
        h('button', { class: key === c ? 'active' : '', type: 'button', onclick: () => navigate('search', { c: key }, { replace: true }) }, ch.name))),
      h('span', { class: 'p-flex' }),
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
  const seen = new Set();
  const cards = grid([]);

  async function more() {
    if (loading || failed || stopped || start >= total) return;
    loading = true;
    paintFooter();
    try {
      const page = await browse(state, start, PAGE);
      if (stopped) return;
      // Douban sometimes returns a few short of a full page mid-list; only an empty page means the end.
      total = page.fetched === 0 ? start : page.total || Infinity;
      start += PAGE;
      const fresh = page.items.filter((x) => !seen.has(x.id) && seen.add(x.id));
      if (!cards.isConnected) results.replaceChildren(cards);
      cards.append(...fresh.map(doubanCard));
      status.textContent = '';
      if (!seen.size && start >= total) results.replaceChildren(emptyState('search', '没有符合条件的影片', '换个筛选条件试试。'));
    } catch {
      failed = true;
      status.replaceChildren(h('span', {}, '加载失败（豆瓣可能限流了）'), ' ',
        h('button', { class: 'btn secondary small', type: 'button', onclick: () => { failed = false; more(); } }, '重试'));
    } finally {
      loading = false;
      paintFooter();
    }
    // Keep filling while the sentinel is still on screen.
    if (!failed && !stopped && start < total && sentinel.getBoundingClientRect().top < innerHeight + 600) more();
  }

  // Placeholder posters while a page loads; a quiet end marker when Douban has no more.
  function paintFooter() {
    if (loading) {
      const skeletons = Array.from({ length: start ? 6 : 12 }, () => h('div', { class: 'card skeleton' }, h('div', { class: 'poster-art' }), h('span', { class: 'card-title' }, '\u00a0')));
      footer.replaceChildren(grid(skeletons), start ? h('p', { class: 'loading-more' }, h('span', { class: 'spinner' }), '正在加载更多…') : '');
    } else if (!failed && start >= total && seen.size) {
      footer.replaceChildren(h('p', { class: 'end-marker' }, `已经到底了 · 共 ${seen.size} 部`));
    } else footer.replaceChildren();
  }

  const observer = new IntersectionObserver((entries) => { if (entries[0].isIntersecting) more(); }, { rootMargin: '600px' });
  observer.observe(sentinel);
  more();
  requestAnimationFrame(() => element.querySelectorAll('.filters .filter-chips .chip.active').forEach((chip) => {
    const row = chip.parentElement;
    row.scrollLeft = chip.offsetLeft - row.clientWidth / 2;
  }));
  return { element, cleanup: () => { stopped = true; observer.disconnect(); } };
}
