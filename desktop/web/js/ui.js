// Small DOM helpers and the shared pieces every page uses: posters, shelves, icons, toasts.
import { proxied } from './api.js';

/** h('div', {class: 'x', onclick}, child, 'text') */
export function h(tag, props = {}, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k === 'style' && typeof v === 'object') Object.assign(el.style, v);
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'html') el.innerHTML = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children.flat()) {
    if (c === null || c === undefined || c === false) continue;
    el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return el;
}

const ICONS = {
  home: '<path d="M3 10.5 12 3l9 7.5V20a1 1 0 0 1-1 1h-5v-6H9v6H4a1 1 0 0 1-1-1z"/>',
  search: '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>',
  clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
  heart: '<path d="M12 20s-7-4.4-9.2-9A5 5 0 0 1 12 6a5 5 0 0 1 9.2 5c-2.2 4.6-9.2 9-9.2 9z"/>',
  gear: '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"/>',
  pause: '<path d="M7 4h3v16H7zM14 4h3v16h-3z" fill="currentColor" stroke="none"/>',
  play: '<path d="M7 4.5v15a1 1 0 0 0 1.5.9l12-7.5a1 1 0 0 0 0-1.8l-12-7.5A1 1 0 0 0 7 4.5z" fill="currentColor" stroke="none"/>',
  heartFill: '<path d="M12 20s-7-4.4-9.2-9A5 5 0 0 1 12 6a5 5 0 0 1 9.2 5c-2.2 4.6-9.2 9-9.2 9z" fill="currentColor"/>',
  refresh: '<path d="M20 11a8 8 0 0 0-14.7-4.3L4 8"/><path d="M4 3v5h5"/><path d="M4 13a8 8 0 0 0 14.7 4.3L20 16"/><path d="M20 21v-5h-5"/>',
  left: '<path d="m15 18-6-6 6-6"/>',
  right: '<path d="m9 18 6-6-6-6"/>',
  back: '<path d="M19 12H5"/><path d="m12 19-7-7 7-7"/>',
  close: '<path d="M18 6 6 18M6 6l12 12"/>',
  list: '<path d="M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01"/>',
  next: '<path d="M5 4.5v15l11-7.5z" fill="currentColor" stroke="none"/><path d="M19 5v14"/>',
  expand: '<path d="M15 3h6v6M9 21H3v-6M21 3l-7 7M3 21l7-7"/>',
  check: '<path d="M20 6 9 17l-5-5"/>',
  airplay: '<path d="M5 17H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2h-1"/><path d="m12 15 5 6H7z"/>',
  alert: '<path d="M12 3 2 21h20z"/><path d="M12 10v4M12 18h.01"/>',
};

export function icon(name, size = 20) {
  const span = h('span', { class: 'icon', 'aria-hidden': 'true' });
  span.innerHTML = `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${ICONS[name]}</svg>`;
  return span;
}

/** Douban images need its Referer, so they go through the proxy; others load directly without a Referer. */
export function imageURL(url) {
  if (!url) return '';
  return /doubanio\.com/.test(url) ? proxied(url) : url;
}

export function poster(url, title) {
  const wrap = h('div', { class: 'poster-art' }, h('span', { class: 'poster-fallback' }, (title || '').slice(0, 6)));
  if (url) {
    const img = h('img', { src: imageURL(url), alt: '', loading: 'lazy', referrerpolicy: 'no-referrer', decoding: 'async' });
    img.addEventListener('load', () => wrap.classList.add('loaded'));
    img.addEventListener('error', () => {
      // Hotlink-protected covers: retry once through the proxy.
      if (!img.dataset.retried && !/^\/api\/proxy/.test(img.src)) {
        img.dataset.retried = '1';
        img.src = proxied(url);
      } else img.remove();
    });
    wrap.append(img);
  }
  return wrap;
}

/** A focusable poster tile: art with optional rating/badge/progress, title and subtitle below. */
export function posterCard({ title, pic, subtitle, badge, rating, progress, onClick, onRemove }) {
  const art = poster(pic, title);
  if (rating) art.append(h('span', { class: 'badge rating' }, `★ ${rating}`));
  if (badge) art.append(h('span', { class: 'badge corner' }, badge));
  if (progress > 0) art.append(h('span', { class: 'progress' }, h('span', { style: { width: `${Math.min(100, progress * 100)}%` } })));
  const card = h('button', { class: 'card', type: 'button', onclick: onClick, title }, art,
    h('span', { class: 'card-title' }, title),
    subtitle ? h('span', { class: 'card-sub' }, subtitle) : null);
  if (onRemove) {
    card.append(h('span', {
      class: 'card-remove', role: 'button', title: '删除',
      onclick: (e) => { e.stopPropagation(); onRemove(); },
    }, icon('close', 14)));
  }
  return card;
}

/** A titled horizontal row of cards with scroll arrows. */
export function shelf(title, cards, { extra, href } = {}) {
  const row = h('div', { class: 'shelf-row' }, cards);
  const scroll = (dir) => row.scrollBy({ left: dir * row.clientWidth * 0.85, behavior: 'smooth' });
  return h('section', { class: 'shelf' },
    h('header', {},
      href ? h('a', { class: 'shelf-title', href }, h('h2', {}, title), icon('right', 20)) : h('h2', {}, title),
      extra || (href ? h('a', { class: 'shelf-more', href }, '查看全部') : null)),
    h('div', { class: 'shelf-body' },
      h('button', { class: 'shelf-arrow left', type: 'button', 'aria-label': '向左', onclick: () => scroll(-1) }, icon('left', 28)),
      row,
      h('button', { class: 'shelf-arrow right', type: 'button', 'aria-label': '向右', onclick: () => scroll(1) }, icon('right', 28))));
}

export function grid(cards) {
  return h('div', { class: 'grid' }, cards);
}

export function emptyState(iconName, title, text, action) {
  return h('div', { class: 'empty' }, icon(iconName, 56), h('h2', {}, title), text ? h('p', {}, text) : null, action || null);
}

let toastTimer;
export function toast(message) {
  let el = document.getElementById('toast');
  if (!el) {
    el = h('div', { id: 'toast', role: 'status' });
    document.body.append(el);
  }
  el.textContent = message;
  el.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove('show'), 3000);
}

export function clock(seconds) {
  if (!Number.isFinite(seconds) || seconds <= 0) return '';
  const t = Math.floor(seconds);
  const hh = Math.floor(t / 3600), mm = Math.floor((t % 3600) / 60), ss = t % 60;
  const p = (n) => String(n).padStart(2, '0');
  return hh ? `${hh}:${p(mm)}:${p(ss)}` : `${mm}:${p(ss)}`;
}
