// 搜索: a live query box on top. Typing searches every source once you pause (like the iPhone app); results
// are grouped across sources and stream in as sources answer. With the box empty: recent searches and the
// 片库 panel (browse by channel and filters).
import { browsePanel } from './browse.js';
import { cacheDetail } from './detail.js';
import { link } from '../router.js';
import { searchAll, searchableSources, pausedSources } from '../sources.js';
import { searches } from '../store.js';
import { group } from '../titles.js';
import { emptyState, grid, h, icon, posterCard } from '../ui.js';

/** Pause after typing before every source is searched, so each keystroke doesn't hit them all. */
const TYPING_PAUSE_MS = 700;

// Kept across visits so coming back from a detail page shows the same results instantly.
const state = { query: '', hits: [], done: 0, total: 0, failed: 0, searching: false, controller: null };

function openGroup(g) {
  // Opening a result is what makes a query worth remembering; partial words typed on the way are not.
  searches.remember(state.query);
  cacheDetail(g);
  location.hash = link('detail', { title: g.title, ...(g.year ? { year: g.year } : {}) });
}

/** Puts the cursor in the search box (the "/" and ⌘K shortcuts). */
export function focusSearchBox() {
  const input = document.querySelector('.search-box input');
  input?.focus();
  input?.select();
}

export function renderSearch(view, params) {
  const input = h('input', { type: 'text', placeholder: '搜索电影、剧集、综艺…', value: params.q || '', autocomplete: 'off', spellcheck: 'false', enterkeyhint: 'search', 'aria-label': '搜索' });
  const clear = h('button', { class: 'sb-clear', type: 'button', title: '清除，回到片库', hidden: !params.q, onclick: () => { input.value = ''; changed(); input.focus(); } }, icon('close', 18));
  const status = h('div', { class: 'search-status' });
  const results = h('div', {});
  const library = h('div', {});
  const form = h('form', { class: 'search-box', onsubmit: (e) => { e.preventDefault(); submit(); } }, icon('search', 22), input, clear);
  view.append(h('div', { class: 'page-pad' }, form, status, results, library));

  let timer = null;
  let panel = null;

  /** Recent searches and 片库, built the first time the box is empty and kept while searching. */
  function showLibrary() {
    status.hidden = true;
    results.hidden = true;
    library.hidden = false;
    if (panel) return;
    const recent = searches.list();
    const chipsRow = recent.length ? h('div', { class: 'recent-searches' },
      h('span', { class: 'filter-label' }, '最近'),
      h('div', { class: 'filter-chips' }, recent.map((q) => h('button', { class: 'chip', type: 'button', onclick: () => { input.value = q; submit(); } }, q))),
      h('button', { class: 'btn ghost small', type: 'button', onclick: (e) => { searches.clear(); e.currentTarget.parentElement.remove(); } }, '清空')) : null;
    panel = browsePanel(params.q ? {} : params);
    library.replaceChildren(...[chipsRow, panel.element].filter(Boolean));
  }

  function showResults(q) {
    library.hidden = true;
    status.hidden = false;
    results.hidden = false;
    // The address follows the query without re-rendering (which would drop the cursor); leaving 片库 gets its
    // own history entry so Back returns to the filters.
    const target = link('search', { q });
    if (!new URLSearchParams(location.hash.split('?')[1] || '').get('q')) history.pushState(null, '', target);
    else history.replaceState(null, '', target);
    run(q);
  }

  function changed() {
    clearTimeout(timer);
    clear.hidden = !input.value;
    const q = input.value.trim();
    if (!q) {
      state.controller?.abort();
      Object.assign(state, { query: '', hits: [], searching: false });
      if (new URLSearchParams(location.hash.split('?')[1] || '').get('q')) history.replaceState(null, '', link('search'));
      showLibrary();
      return;
    }
    timer = setTimeout(() => showResults(q), TYPING_PAUSE_MS);
  }

  function submit() {
    clearTimeout(timer);
    const q = input.value.trim();
    clear.hidden = !input.value;
    if (!q) return;
    searches.remember(q);
    showResults(q);
  }

  // Chinese input: wait for the pinyin to become characters before searching.
  input.addEventListener('input', (e) => { if (!e.isComposing) changed(); });
  input.addEventListener('compositionend', changed);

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
    if (view.isConnected) paint();
  }

  if (params.q) {
    results.hidden = false;
    run(params.q);
  } else showLibrary();
  // Arriving on 搜索 puts the cursor in the box, ready to type.
  requestAnimationFrame(() => { if (!params.q) input.focus(); });
  return () => { clearTimeout(timer); panel?.cleanup(); };
}
