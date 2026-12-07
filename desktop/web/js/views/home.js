// 首页: continue watching, then Douban rows shuffled per launch, growing as it scrolls into an endless grid.
import { api } from '../api.js';
import { browse, EXTRA_SHELVES, SHELF_LINKS } from '../catalog.js';
import { link, navigate } from '../router.js';
import { history } from '../store.js';
import { clock, grid, h, posterCard, shelf } from '../ui.js';

const SHELVES = [
  ['热门电影', 'movie', '热门'], ['热门剧集', 'tv', '热门'], ['最新电影', 'movie', '最新'], ['豆瓣高分', 'movie', '豆瓣高分'],
  ['国产剧', 'tv', '国产剧'], ['美剧', 'tv', '美剧'], ['韩剧', 'tv', '韩剧'], ['日本动画', 'tv', '日本动画'], ['综艺', 'tv', '综艺'], ['纪录片', 'tv', '纪录片'],
];

const cache = new Map();

export function doubanCard(item, badge) {
  return posterCard({
    title: item.title,
    pic: item.cover,
    badge,
    rating: item.rating && item.rating !== '0' ? item.rating : null,
    onClick: () => navigate('detail', { title: item.title }),
  });
}

export function historyCard(record, { removable = false, onRemoved } = {}) {
  return posterCard({
    title: record.title,
    pic: record.pic,
    subtitle: [record.episodeCount > 1 ? record.episodeName : null, clock(record.position)].filter(Boolean).join(' · ') || '继续观看',
    progress: record.duration > 0 ? record.position / record.duration : 0,
    onClick: () => navigate('detail', { title: record.title, ...(record.year ? { year: record.year } : {}) }),
    onRemove: removable ? () => { history.remove(record.titleKey); onRemoved?.(); } : null,
  });
}

const PAGE = 24;
const shuffle = (list) => {
  const a = [...list];
  for (let i = a.length - 1; i > 0; i -= 1) {
    const j = Math.floor(Math.random() * (i + 1));
    [a[i], a[j]] = [a[j], a[i]];
  }
  return a;
};

// This launch's rows: classic ones in a fresh order, then the extra ones shuffled, so each open looks different.
// Fixed until the app restarts, so coming back to 首页 shows the same page.
const LINEUP = [
  ...shuffle(SHELVES.map(([title, type, tag]) => ({ title, load: (start) => api.douban(type, tag, start, PAGE), href: SHELF_LINKS[title] && link('search', { ...SHELF_LINKS[title], title }) }))),
  ...shuffle(EXTRA_SHELVES.map(([title, query]) => ({ title, load: async (start) => (await browse(query, start, PAGE)).items, href: link('search', { ...query, title }) }))),
];

/** The top of a row in a new order with about a third of it swapped for titles from deeper in the list. */
function mixFresh(top, deeper) {
  const seen = new Set(top.map((x) => x.id));
  const fresh = shuffle(deeper.filter((x) => !seen.has(x.id) && seen.add(x.id))).slice(0, Math.floor(top.length / 3));
  const result = shuffle(top).slice(0, top.length - fresh.length);
  for (const item of fresh) result.splice(Math.floor(Math.random() * (result.length + 1)), 0, item);
  return result;
}

const skeletons = (n) => Array.from({ length: n }, () => h('div', { class: 'card skeleton' }, h('div', { class: 'poster-art' })));

function doubanShelf(def) {
  const section = shelf(def.title, skeletons(8), def.href ? { href: def.href } : {});
  const row = section.querySelector('.shelf-row');
  const fill = (entry) => {
    if (!entry.items.length) section.remove();
    else row.replaceChildren(...entry.items.map((x) => doubanCard(x)));
  };
  if (cache.has(def.title)) fill(cache.get(def.title));
  else {
    const deeper = def.load(PAGE * (1 + Math.floor(Math.random() * 3))).catch(() => []);
    def.load(0).then(async (top) => {
      const entry = { items: mixFresh(top, await deeper), next: PAGE, done: !top.length };
      cache.set(def.title, entry);
      fill(entry);
    }).catch(() => section.remove());
  }
  // Scrolling near the end of the row loads the next page, until Douban runs out.
  let loading = false;
  row.addEventListener('scroll', async () => {
    const entry = cache.get(def.title);
    if (!entry || loading || entry.done || row.scrollLeft + row.clientWidth < row.scrollWidth - row.clientWidth) return;
    loading = true;
    const placeholders = skeletons(4);
    row.append(...placeholders);
    try {
      const known = new Set(entry.items.map((x) => x.id));
      const page = await def.load(entry.next);
      entry.next += PAGE;
      if (!page.length) entry.done = true;
      const next = page.filter((x) => !known.has(x.id));
      entry.items.push(...next);
      row.append(...next.map((x) => doubanCard(x)));
    } catch { /* try again on the next scroll */ }
    placeholders.forEach((p) => p.remove());
    loading = false;
  }, { passive: true });
  return section;
}

/** 首页 grows as it scrolls: a few rows at a time, then an endless grid of popular titles. */
export function renderHome(view) {
  const recent = history.list().slice(0, 20);
  if (recent.length) view.append(shelf('继续观看', recent.map((r) => historyCard(r))));
  const sentinel = h('div', { class: 'browse-sentinel' });
  const footer = h('div', {});
  view.append(footer, sentinel);
  let shown = 0;
  let tail = null;
  let tailStart = 0;
  let loading = false;
  let stopped = false;

  async function more() {
    if (loading || stopped) return;
    if (shown < LINEUP.length) {
      const next = LINEUP.slice(shown, shown + 4);
      shown += next.length;
      footer.before(...next.map(doubanShelf));
    } else {
      loading = true;
      if (!tail) {
        tail = grid([]);
        footer.before(h('section', { class: 'shelf home-more' }, h('header', {}, h('h2', {}, '更多好片')), tail));
      }
      footer.replaceChildren(h('p', { class: 'loading-more' }, h('span', { class: 'spinner' }), '正在加载更多…'));
      try {
        const page = await browse({ c: 'movie', sort: 'T' }, tailStart, 30);
        if (stopped) return;
        tailStart += 30;
        tail.append(...page.items.map((x) => doubanCard(x)));
        footer.replaceChildren(page.fetched ? '' : h('p', { class: 'end-marker' }, '已经到底了'));
        if (!page.fetched) stopped = true;
      } catch {
        footer.replaceChildren(h('p', { class: 'end-marker' }, h('button', { class: 'btn secondary', type: 'button', onclick: () => more() }, '加载失败，重试')));
      } finally {
        loading = false;
      }
    }
    // Keep filling while the bottom is still on screen.
    requestAnimationFrame(() => { if (!stopped && sentinel.getBoundingClientRect().top < innerHeight + 600) more(); });
  }

  const observer = new IntersectionObserver((entries) => { if (entries[0].isIntersecting) more(); }, { rootMargin: '600px' });
  observer.observe(sentinel);
  more();
  return () => { stopped = true; observer.disconnect(); };
}
