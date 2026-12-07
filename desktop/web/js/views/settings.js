// 设置: playback preferences, which sources to search, paused sources.
import { allSources, pausedSources } from '../sources.js';
import { disabledSources, history, searches, settings, sourceHealth } from '../store.js';
import { account, login, logout, syncNow, syncServer, syncState } from '../sync.js';
import { h, toast } from '../ui.js';

/** 账号同步: sign in once per device; history and favorites then follow the account. */
function accountPanel(repaint) {
  if (!syncServer()) return null;
  const session = account();
  const st = syncState();
  const error = st.error ? h('p', { class: 'sync-error' }, st.error) : null;
  if (session) {
    const status = st.syncing ? '正在同步…' : st.lastSynced ? `上次同步 ${new Date(st.lastSynced).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}` : '';
    return h('section', { class: 'panel' },
      h('h2', {}, '账号同步'),
      h('div', { class: 'setting' },
        h('span', {}, h('b', {}, `已登录：${session.username}`), h('small', {}, status || '观看进度和收藏会在登录同一账号的设备间同步')),
        h('span', { class: 'row' },
          h('button', { class: 'btn secondary small', type: 'button', disabled: st.syncing, onclick: () => syncNow() }, '立即同步'),
          h('button', { class: 'btn ghost small', type: 'button', onclick: async () => { await logout(); toast('已退出登录'); repaint(); } }, '退出登录'))),
      error);
  }
  const user = h('input', { class: 'text-input', type: 'text', placeholder: '用户名', autocomplete: 'username', autocapitalize: 'off', spellcheck: false });
  const pass = h('input', { class: 'text-input', type: 'password', placeholder: '密码（至少 6 位）', autocomplete: 'current-password' });
  const message = h('p', { class: 'sync-error' });
  const submit = (register) => async (e) => {
    e.preventDefault();
    const buttons = form.querySelectorAll('button');
    buttons.forEach((b) => { b.disabled = true; });
    message.textContent = '';
    try {
      await login(user.value.trim(), pass.value, register);
      toast(register ? '注册成功，已开始同步' : '已登录，已开始同步');
      repaint();
    } catch (err) {
      message.textContent = err.message;
      buttons.forEach((b) => { b.disabled = false; });
    }
  };
  const form = h('form', { class: 'account-form', onsubmit: submit(false) },
    user, pass,
    h('button', { class: 'btn primary small', type: 'submit' }, '登录'),
    h('button', { class: 'btn secondary small', type: 'button', onclick: submit(true) }, '注册新账号'));
  return h('section', { class: 'panel' },
    h('h2', {}, '账号同步'),
    h('p', { class: 'muted' }, '在电脑、iPhone 和 Apple TV 上登录同一个账号，观看进度和收藏会自动同步。第一次用请点「注册新账号」。'),
    form, message, error);
}

function toggleRow(label, hint, checked, onChange) {
  const input = h('input', { type: 'checkbox', checked, onchange: (e) => onChange(e.target.checked) });
  return h('label', { class: 'setting' }, h('span', {}, h('b', {}, label), hint ? h('small', {}, hint) : null), h('span', { class: 'switch' }, input, h('i')));
}

export function renderSettings(view) {
  const paint = () => {
    const s = settings.get();
    const paused = pausedSources();
    const sources = allSources().filter((x) => !(s.filterAdult && x.isAdult));
    const enabledCount = sources.filter((x) => !disabledSources.has(x.url)).length;
    view.replaceChildren(h('div', { class: 'page-pad settings' },
      h('header', { class: 'page-head' }, h('h1', {}, '设置')),
      accountPanel(paint),
      h('section', { class: 'panel' },
        h('h2', {}, '播放'),
        toggleRow('自动播放下一集', '一集播完后自动开始下一集', s.autoplayNext, (v) => settings.set({ autoplayNext: v })),
        toggleRow('过滤广告', '跳过片源插在视频里的广告片段', s.filterAds, (v) => settings.set({ filterAds: v })),
        toggleRow('隐藏成人内容', '不搜索成人片源，搜索结果里也会过滤', s.filterAdult, (v) => { settings.set({ filterAdult: v }); paint(); })),
      paused.length ? h('section', { class: 'panel' },
        h('header', {}, h('h2', {}, `已暂停的点播源（${paused.length}）`),
          h('button', { class: 'btn secondary small', type: 'button', onclick: () => { sourceHealth.resumeAll(); toast('已全部恢复'); paint(); } }, '全部恢复')),
        h('p', { class: 'muted' }, '连续几次搜索都失败的源会暂停一段时间，搜索更快。详情页的「查找更多来源」仍然会搜索它们。'),
        paused.map((x) => h('div', { class: 'setting' },
          h('span', {}, h('b', {}, x.name), h('small', {}, `暂停到 ${new Date(sourceHealth.pausedUntil(x.url)).toLocaleString()}`)),
          h('button', { class: 'btn ghost small', type: 'button', onclick: () => { sourceHealth.resume(x.url); paint(); } }, '恢复')))) : null,
      h('section', { class: 'panel' },
        h('h2', {}, `点播源（启用 ${enabledCount} / ${sources.length}）`),
        h('p', { class: 'muted' }, '关掉的源不会被搜索。前面的源在国内访问更稳定。'),
        h('div', { class: 'source-list' }, sources.map((x) => toggleRow(x.name, null, !disabledSources.has(x.url), () => { disabledSources.toggle(x.url); paint(); })))),
      h('section', { class: 'panel' },
        h('h2', {}, '数据'),
        h('div', { class: 'row' },
          h('button', { class: 'btn secondary', type: 'button', onclick: () => { history.clear(); toast('已清空观看历史'); } }, '清空观看历史'),
          h('button', { class: 'btn secondary', type: 'button', onclick: () => { searches.clear(); toast('已清空搜索历史'); } }, '清空搜索历史'))),
      h('p', { class: 'muted about' }, 'LibreTV 桌面版 · 基于开源项目 LibreTV（AGPL-3.0），播放使用 hls.js（Apache-2.0）')));
  };
  paint();
  // Keep the sync status line current; typing in the login form isn't interrupted because it only repaints when signed in.
  const onState = () => { if (account()) paint(); };
  window.addEventListener('ltv:syncstate', onState);
  return () => window.removeEventListener('ltv:syncstate', onState);
}
