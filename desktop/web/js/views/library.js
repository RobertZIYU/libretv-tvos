// 历史 and 收藏.
import { historyCard } from './home.js';
import { navigate } from '../router.js';
import { favorites, history } from '../store.js';
import { emptyState, grid, h, posterCard } from '../ui.js';

export function renderHistory(view) {
  const paint = () => {
    const list = history.list();
    view.replaceChildren(h('div', { class: 'page-pad' },
      h('header', { class: 'page-head' }, h('h1', {}, '观看历史'),
        list.length ? h('button', { class: 'btn ghost small', type: 'button', onclick: () => { history.clear(); paint(); } }, '清空') : null),
      list.length ? grid(list.map((r) => historyCard(r, { removable: true, onRemoved: paint })))
        : emptyState('clock', '还没有观看记录', '看过的影片会出现在这里，下次从上次的位置继续。')));
  };
  paint();
}

export function renderFavorites(view) {
  const list = favorites.list();
  view.append(h('div', { class: 'page-pad' },
    h('header', { class: 'page-head' }, h('h1', {}, '我的收藏')),
    list.length ? grid(list.map((f) => posterCard({
      title: f.title,
      pic: f.pic,
      subtitle: [f.year, f.typeName].filter(Boolean).join(' · '),
      onClick: () => navigate('detail', { title: f.title, ...(f.year ? { year: f.year } : {}) }),
    }))) : emptyState('heart', '还没有收藏', '在影片详情页点「收藏」，就会出现在这里。')));
}
