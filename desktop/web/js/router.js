// Hash routes (#/home, #/detail?title=…): render the page, mark the tab, restore scroll on back.

const routes = new Map();
const scrollPositions = new Map();
let cleanup = null;
let current = null;

export function route(name, render) {
  routes.set(name, render);
}

export function parse(hash = location.hash) {
  const [path, query = ''] = hash.replace(/^#\/?/, '').split('?');
  return { name: path || 'home', params: Object.fromEntries(new URLSearchParams(query)) };
}

export function link(name, params = {}) {
  const q = new URLSearchParams(params).toString();
  return `#/${name}${q ? `?${q}` : ''}`;
}

export function navigate(name, params = {}, { replace = false } = {}) {
  const target = link(name, params);
  if (replace) location.replace(target);
  else location.hash = target;
}

function render() {
  if (current) scrollPositions.set(current, window.scrollY);
  cleanup?.();
  cleanup = null;
  const { name, params } = parse();
  const view = document.getElementById('view');
  view.replaceChildren();
  document.querySelectorAll('[data-tab]').forEach((t) => t.classList.toggle('active', t.dataset.tab === name));
  const renderer = routes.get(name) || routes.get('home');
  current = location.hash;
  const saved = scrollPositions.get(current) ?? 0;
  const result = renderer(view, params);
  if (typeof result === 'function') cleanup = result;
  requestAnimationFrame(() => window.scrollTo(0, saved));
}

/** Re-renders the current page in place (keeping its scroll), e.g. after a sync changed what it shows. */
export function refresh() {
  if (current === location.hash) render();
}

export function startRouter() {
  window.addEventListener('hashchange', render);
  render();
}
