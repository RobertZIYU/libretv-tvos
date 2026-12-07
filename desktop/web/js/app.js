// Entry: loads the source list, then starts the router.
import { route, startRouter } from './router.js';
import { openSearchModal } from './search-modal.js';
import { loadSources } from './sources.js';
import { startSync } from './sync.js';
import { renderDetail } from './views/detail.js';
import { renderHome } from './views/home.js';
import { renderFavorites, renderHistory } from './views/library.js';
import { renderSearch } from './views/search.js';
import { renderSettings } from './views/settings.js';
import { emptyState, h } from './ui.js';

route('home', renderHome);
route('search', renderSearch);
route('browse', renderSearch); // links from before 分类 moved into 搜索
route('history', renderHistory);
route('favorites', renderFavorites);
route('settings', renderSettings);
route('detail', renderDetail);

// "/" or ⌘K / Ctrl+K opens search from anywhere.
document.addEventListener('keydown', (e) => {
  if (document.body.classList.contains('playing') || document.body.classList.contains('modal-open')) return;
  const slash = e.key === '/' && !(e.target instanceof HTMLInputElement);
  const cmdK = e.key.toLowerCase() === 'k' && (e.metaKey || e.ctrlKey);
  if (slash || cmdK) {
    e.preventDefault();
    openSearchModal({ from: document.querySelector('.search-box') || undefined });
  }
});
window.addEventListener('scroll', () => document.body.classList.toggle('scrolled', window.scrollY > 8), { passive: true });

loadSources().then(() => { startRouter(); startSync(); }).catch((err) => {
  document.getElementById('view').replaceChildren(emptyState('alert', 'LibreTV 没有启动成功', err.message,
    h('button', { class: 'btn primary', type: 'button', onclick: () => location.reload() }, '重试')));
});
