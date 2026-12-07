// 搜索: query box on top. With a query: results grouped across sources (streamed as sources answer).
// Without one: recent searches and the 片库 panel (browse by channel and filters).
import { browsePanel } from './browse.js';
import { openSearchModal } from '../search-modal.js';
import { cacheDetail } from './detail.js';
import { navigate } from '../router.js';
import { searchAll, searchableSources, pausedSources } from '../sources.js';
import { searches } from '../store.js';
import { group } from '../titles.js';
import { emptyState, grid, h, icon, posterCard } from '../ui.js';

// Kept across visits so coming back from a detail page shows the same results instantly.
const state = { query: '', hits: [], done: 0, total: 0, failed: 0, searching: false, controller: null };

function openGroup(g) {
  cacheDetail(g);
  navigate('detail', { title: g.title, ...(g.year ? { year: g.year } : {}) });
}

export function renderSearch(view, params) {
  const input = h('input', { type: 'search', placeholder: '搜索电影、剧集、综艺…', value: params.q || '', autocomplete: 'off', spellcheck: 'false' });
  // Clearing the box (✕) goes back to 片库; clicking it opens the centered search with live guesses.
  input.addEventListener('search', () => { if (!input.value.trim() && params.q) navigate('search', {}, { replace: true }); });
  input.readOnly = true;
  const openModal = () => openSearchModal({ query: params.q || '', from: form });
  const status = h('div', { class: 'search-status' });
  const results = h('div', {});
  const form = h('form', { class: 'search-box', onsubmit: (e) => { e.preventDefault(); go(input.value); } },
    icon('search', 22), input,
    params.q ? h('button', { class: 'sb-clear', type: 'button', title: '清除，回到片库', onclick: (e) => { e.stopPropagation(); navigate('search', {}, { replace: true }); } }, icon('close', 18)) : null,
    h('button', { class: 'btn primary', type: 'submit' }, '搜索'));
  form.addEventListener('click', (e) => { if (!e.target.closest('button[type=submit]') || !input.value) openModal(); });
  input.addEventListener('keydown', (e) => { if (e.key.length === 1 || e.key === 'Enter') { e.preventDefault(); openModal(); } });
  view.append(h('div', { class: 'page-pad' }, form, status, results));

  function go(text) {
    const q = text.trim();
    if (!q) { if (params.q) navigate('search', {}, { replace: true }); return; }
    // From 片库 the search gets its own history entry, so Back returns to the filters.
    if (params.q !== q) navigate('search', { q }, { replace: !!params.q });
    else run(q);
  }

  if (!params.q) {
    const recent = searches.list();
    const chipsRow = recent.length ? h('div', { class: 'recent-searches' },
      h('span', { class: 'filter-label' }, '最近'),
      h('div', { class: 'filter-chips' }, recent.map((q) => h('button', { class: 'chip', type: 'button', onclick: () => go(q) }, q))),
      h('button', { class: 'btn ghost small', type: 'button', onclick: (e) => { searches.clear(); e.currentTarget.parentElement.remove(); } }, '清空')) : null;
    const panel = browsePanel(params);
    status.remove();
    results.replaceWith(...[chipsRow, panel.element].filter(Boolean));
    return panel.cleanup;
  }

  function paint() {
    const groups = group(state.hits, state.query);
    status.replaceChildren();
    if (state.searching) status.append(h('span', { class: 'spinner' }), `正在搜索 ${state.done}/${state.total} 个来源…`);
    else if (state.query) status.append(groups.length ? `找到 ${groups.length} 个结果` : `没有找到「${state.query}」`);
    if (!state.searching && state.failed) status.append(h('span', { class: 'muted' }, ` · ${state.failed} 个来源失败`));
    const paused = pausedSources().length;
    if (paused) status.append(h('span', { class: 'muted' }, ` · ${paused} 个来源连续失败，已暂停`));
    if (!groups.length) {
      results.replaceChildren(state.searching || !state.query ? '' : emptyState('search', `没有找到「${state.query}」`, '换个关键词，或者去掉季数、年份再试试。'));
      return;
    }
    results.replaceChildren(grid(groups.map((g) => posterCard({
      title: g.title,
      pic: g.pic,
      subtitle: [g.year, g.typeName].filter(Boolean).join(' · '),
      badge: g.hits.length > 1 ? `${g.hits.length} 个来源` : g.hits[0].sourceName,
      onClick: () => openGroup(g),
    }))));
  }

  async function run(q) {
    if (q === state.query && (state.searching || state.hits.length)) { paint(); return; }
    state.controller?.abort();
    const controller = new AbortController();
    Object.assign(state, { query: q, hits: [], done: 0, failed: 0, total: searchableSources().length, searching: true, controller });
    paint();
    try {
      await searchAll(q, (hits, outcome) => {
        if (controller.signal.aborted) return;
        state.done += 1;
        if (!outcome.ok) state.failed += 1;
        state.hits.push(...hits);
        if (view.isConnected) paint();
      }, { signal: controller.signal });
    } catch (err) {
      if (err.name === 'AbortError') return;
    }
    if (controller.signal.aborted) return;
    state.searching = false;
    if (state.hits.length) searches.remember(q);
    if (view.isConnected) paint();
  }

  run(params.q);
}
