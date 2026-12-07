// Spotlight-style search: the search bar floats to the center, guesses appear as you type
// (instant local matches, then Douban suggestions), Enter searches every source.
import { api } from './api.js';
import { navigate } from './router.js';
import { favorites, history, searches } from './store.js';
import { normalize } from './titles.js';
import { h, icon, imageURL } from './ui.js';

const DEBOUNCE_MS = 200;
const suggestCache = new Map();
let open = null;

async function doubanSuggest(q, signal) {
  if (suggestCache.has(q)) return suggestCache.get(q);
  const url = `/api/proxy?url=${encodeURIComponent(`https://movie.douban.com/j/subject_suggest?q=${encodeURIComponent(q)}`)}`;
  const res = await fetch(url, { signal });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const list = (await res.json()).filter((x) => x.type === 'movie' && x.title).map((x) => ({
    title: x.title,
    year: x.year,
    pic: x.img,
    kind: Number(x.episode) > 0 ? `剧集 · ${x.episode}集` : '电影',
    sub: x.sub_title && x.sub_title !== x.title ? x.sub_title : '',
  }));
  suggestCache.set(q, list);
  return list;
}

/** Titles the user already knows (history, favorites) matching the query, shown before Douban answers. */
function localMatches(q) {
  const key = normalize(q);
  const seen = new Set();
  const out = [];
  for (const item of [...history.list(), ...favorites.list()]) {
    if (!normalize(item.title).includes(key) || seen.has(item.titleKey)) continue;
    seen.add(item.titleKey);
    out.push({ title: item.title, year: item.year, pic: item.pic, kind: history.find(item.title) ? '看过' : '收藏', sub: '' });
  }
  return out.slice(0, 4);
}

/** from: the element the bar floats up from (for the animation). */
export function openSearchModal({ query = '', from } = {}) {
  if (open) { open.input.focus(); return; }
  const input = h('input', { type: 'text', value: query, placeholder: '搜索电影、剧集、综艺…', autocomplete: 'off', spellcheck: 'false', enterkeyhint: 'search' });
  const list = h('div', { class: 'sm-list', role: 'listbox' });
  const panel = h('div', { class: 'sm-panel', role: 'dialog', 'aria-label': '搜索' },
    h('div', { class: 'sm-bar' }, icon('search', 24), input, h('kbd', {}, 'esc')),
    list);
  const backdrop = h('div', { class: 'sm-backdrop' }, panel);
  document.body.append(backdrop);
  document.body.classList.add('modal-open');

  let rows = [];          // [{el, run}]
  let active = 0;
  let timer = null;
  let controller = null;
  let douban = [];
  let doubanFor = '';
  let loading = false;

  function close() {
    if (!backdrop.isConnected) return;
    clearTimeout(timer);
    controller?.abort();
    document.removeEventListener('keydown', onKey, true);
    backdrop.classList.remove('show');
    setTimeout(() => backdrop.remove(), 180);
    document.body.classList.remove('modal-open');
    open = null;
  }
  const searchAll = (q) => { close(); searches.remember(q); navigate('search', { q }); };
  const openTitle = (title) => { close(); navigate('detail', { title }); };

  function row(content, run, extraClass = '') {
    const el = h('button', { class: `sm-row ${extraClass}`, type: 'button', role: 'option', onclick: run, onmousemove: () => setActive(rows.findIndex((r) => r.el === el)) }, content);
    rows.push({ el, run });
    return el;
  }
  const titleRow = (s) => row([
    h('span', { class: 'sm-thumb' }, s.pic ? h('img', { src: imageURL(s.pic), alt: '', referrerpolicy: 'no-referrer', loading: 'lazy' }) : icon('play', 16)),
    h('span', { class: 'sm-text' }, h('b', {}, s.title), h('small', {}, [s.year, s.kind, s.sub].filter(Boolean).join(' · '))),
    h('span', { class: 'sm-go' }, icon('right', 16)),
  ], () => openTitle(s.title));

  function setActive(i) {
    if (i < 0 || i >= rows.length) return;
    rows[active]?.el.classList.remove('active');
    active = i;
    rows[active].el.classList.add('active');
    rows[active].el.scrollIntoView({ block: 'nearest' });
  }

  function paint() {
    const q = input.value.trim();
    rows = [];
    const parts = [];
    if (!q) {
      const recent = searches.list().slice(0, 8);
      if (recent.length) {
        parts.push(h('div', { class: 'sm-head' }, h('span', {}, '最近搜索'),
          h('button', { class: 'sm-clear', type: 'button', onclick: () => { searches.clear(); paint(); input.focus(); } }, '清空')));
        parts.push(...recent.map((r) => row([h('span', { class: 'sm-thumb plain' }, icon('clock', 16)), h('span', { class: 'sm-text' }, h('b', {}, r))], () => searchAll(r))));
      } else {
        parts.push(h('p', { class: 'sm-hint' }, '输入片名，边打字边猜；回车在所有片源里搜索。'));
      }
    } else {
      parts.push(row([h('span', { class: 'sm-thumb plain' }, icon('search', 16)), h('span', { class: 'sm-text' }, h('b', {}, `在所有片源中搜索「${q}」`)), h('kbd', {}, '↵')], () => searchAll(q), 'sm-all'));
      const local = localMatches(q);
      const known = new Set(local.map((x) => normalize(x.title)));
      const guesses = doubanFor === q ? douban.filter((x) => !known.has(normalize(x.title))) : [];
      const recentHits = searches.list().filter((r) => r !== q && normalize(r).includes(normalize(q))).slice(0, 3);
      if (local.length || guesses.length) parts.push(h('div', { class: 'sm-head' }, h('span', {}, '猜你要找'), loading ? h('span', { class: 'spinner' }) : null));
      parts.push(...local.map(titleRow), ...guesses.map(titleRow));
      if (!local.length && !guesses.length && loading) parts.push(h('div', { class: 'sm-head' }, h('span', {}, '正在猜…'), h('span', { class: 'spinner' })));
      if (recentHits.length) {
        parts.push(h('div', { class: 'sm-head' }, h('span', {}, '最近搜索')));
        parts.push(...recentHits.map((r) => row([h('span', { class: 'sm-thumb plain' }, icon('clock', 16)), h('span', { class: 'sm-text' }, h('b', {}, r))], () => searchAll(r))));
      }
    }
    list.replaceChildren(...parts);
    active = 0;
    if (rows.length && q) rows[0].el.classList.add('active');
  }

  function guess() {
    const q = input.value.trim();
    clearTimeout(timer);
    controller?.abort();
    if (!q) { loading = false; paint(); return; }
    loading = !suggestCache.has(q);
    if (!loading) { douban = suggestCache.get(q); doubanFor = q; }
    paint();
    if (!loading) return;
    timer = setTimeout(async () => {
      controller = new AbortController();
      try {
        douban = await doubanSuggest(q, controller.signal);
        doubanFor = q;
      } catch (err) {
        if (err.name === 'AbortError') return;
        douban = [];
        doubanFor = q;
      }
      if (input.value.trim() !== q || !backdrop.isConnected) return;
      loading = false;
      paint();
    }, DEBOUNCE_MS);
  }

  function onKey(e) {
    if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close(); return; }
    if (e.key === 'ArrowDown') { e.preventDefault(); setActive(Math.min(rows.length - 1, active + (rows[active]?.el.classList.contains('active') ? 1 : 0))); return; }
    if (e.key === 'ArrowUp') { e.preventDefault(); setActive(Math.max(0, active - 1)); return; }
    if (e.key === 'Enter' && !e.isComposing) {
      e.preventDefault();
      const q = input.value.trim();
      const current = rows[active];
      if (current?.el.classList.contains('active')) current.run();
      else if (q) searchAll(q);
    }
  }

  input.addEventListener('input', guess);
  document.addEventListener('keydown', onKey, true);
  backdrop.addEventListener('mousedown', (e) => { if (e.target === backdrop) close(); });

  // The bar floats from where it was clicked to the center.
  if (from) {
    const a = from.getBoundingClientRect();
    const b = panel.getBoundingClientRect();
    panel.style.transform = `translate(${a.left - b.left}px, ${a.top - b.top}px) scale(${a.width / b.width}, 1)`;
    panel.style.transformOrigin = 'top left';
  }
  requestAnimationFrame(() => requestAnimationFrame(() => {
    backdrop.classList.add('show');
    panel.style.transform = '';
  }));
  input.focus();
  input.setSelectionRange(input.value.length, input.value.length);
  guess();
  open = { input, close };
}

export const closeSearchModal = () => open?.close();
