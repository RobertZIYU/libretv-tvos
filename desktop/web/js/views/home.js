// 首页: continue watching, then Douban shelves (same categories as the TV app).
import { api } from '../api.js';
import { SHELF_LINKS } from '../catalog.js';
import { link, navigate } from '../router.js';
import { history } from '../store.js';
import { clock, h, posterCard, shelf } from '../ui.js';

const SHELVES = [
  ['热门电影', 'movie', '热门'], ['热门剧集', 'tv', '热门'], ['最新电影', 'movie', '最新'], ['豆瓣高分', 'movie', '豆瓣高分'],
  ['国产剧', 'tv', '国产剧'], ['美剧', 'tv', '美剧'], ['韩剧', 'tv', '韩剧'], ['日本动画', 'tv', '日本动画'], ['综艺', 'tv', '综艺'], ['纪录片', 'tv', '纪录片'],
];

const cache = new Map();

export function doubanCard(item) {
  return posterCard({
    title: item.title,
    pic: item.cover,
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

function doubanShelf([title, type, tag]) {
  const key = `${type}:${tag}`;
  const placeholder = Array.from({ length: 8 }, () => h('div', { class: 'card skeleton' }, h('div', { class: 'poster-art' })));
  const target = SHELF_LINKS[title];
  const section = shelf(title, placeholder, target ? { href: link('search', { ...target, title }) } : {});
  const row = section.querySelector('.shelf-row');
  const fill = (items) => {
    if (!items.length) section.remove();
    else row.replaceChildren(...items.map(doubanCard));
  };
  if (cache.has(key)) fill(cache.get(key));
  else {
    api.douban(type, tag).then((items) => { cache.set(key, items); fill(items); }).catch(() => section.remove());
  }
  // Scrolling near the end of the row loads the next page, until Douban runs out.
  let loading = false;
  let done = false;
  row.addEventListener('scroll', async () => {
    if (loading || done || row.scrollLeft + row.clientWidth < row.scrollWidth - row.clientWidth) return;
    const items = cache.get(key);
    if (!items) return;
    loading = true;
    const placeholders = Array.from({ length: 4 }, () => h('div', { class: 'card skeleton' }, h('div', { class: 'poster-art' })));
    row.append(...placeholders);
    try {
      const known = new Set(items.map((x) => x.id));
      const next = (await api.douban(type, tag, items.length)).filter((x) => !known.has(x.id));
      if (!next.length) done = true;
      items.push(...next);
      row.append(...next.map(doubanCard));
    } catch { /* try again on the next scroll */ }
    placeholders.forEach((p) => p.remove());
    loading = false;
  }, { passive: true });
  return section;
}

export function renderHome(view) {
  const recent = history.list().slice(0, 20);
  if (recent.length) view.append(shelf('继续观看', recent.map((r) => historyCard(r))));
  for (const s of SHELVES) view.append(doubanShelf(s));
}
