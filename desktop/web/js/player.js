// Full-screen player: hls.js with ad filtering, auto-hiding controls, episode and source panels,
// progress saved to history, next episode autoplay, and automatic switch to the next source when one fails.
/* global Hls */
import { api } from './api.js';
import { stripAdGroups } from './ad-filter.js';
import { playableURL, sourceConfig } from './probe.js';
import { history, settings } from './store.js';
import { episodeLabel, hitId } from './titles.js';
import { clock, h, icon } from './ui.js';

const STARTUP_TIMEOUT_MS = 25000;
// WebKit (the Mac app, Safari) can send video to an AirPlay device.
const CAN_AIRPLAY = !!window.WebKitPlaybackTargetAvailabilityEvent;
const SAVE_EVERY_MS = 5000;

function adFreeLoader() {
  const Base = Hls.DefaultConfig.loader;
  return class extends Base {
    load(context, config, callbacks) {
      if (context.type === 'manifest' || context.type === 'level') {
        const onSuccess = callbacks.onSuccess;
        callbacks.onSuccess = (response, stats, ctx, details) => {
          if (typeof response.data === 'string') response.data = stripAdGroups(response.data);
          onSuccess(response, stats, ctx, details);
        };
      }
      super.load(context, config, callbacks);
    }
  };
}

let active = null;

/**
 * opts: {title, year, typeName, pic, candidates: [hit] (first = chosen source), details: Map(hitId → detail),
 *        episodeIndex, position, onClose}
 */
export function openPlayer(opts) {
  active?.close();
  const p = {
    candidates: opts.candidates,
    details: opts.details,
    index: 0,                 // into candidates
    tried: new Set(),
    episodeIndex: opts.episodeIndex,
    hls: null,
    startupTimer: null,
    lastSave: 0,
    recovered: false,
    started: false,
    panel: null,
    airplay: false,          // native playback of the source's own URL, which an AirPlay device can fetch itself
  };
  const hit = () => p.candidates[p.index];
  const episodes = () => p.details.get(hitId(hit()))?.episodes || [];
  const { filterAds, autoplayNext } = settings.get();

  // —— DOM ——
  const video = h('video', { playsinline: true, preload: 'auto', 'x-webkit-airplay': 'allow' });
  const titleEl = h('div', { class: 'p-title' });
  const subEl = h('div', { class: 'p-sub' });
  const banner = h('div', { class: 'p-banner' });
  const spinner = h('div', { class: 'p-spinner' }, h('span', { class: 'spinner large' }));
  const errorBox = h('div', { class: 'p-error' });
  const bigPlay = h('button', { class: 'p-bigplay', type: 'button', 'aria-label': '播放', onclick: () => togglePlay() }, icon('play', 56));
  const fill = h('div', { class: 'p-fill' });
  const buffered = h('div', { class: 'p-buffered' });
  const knob = h('div', { class: 'p-knob' });
  const hover = h('div', { class: 'p-hover' });
  const bar = h('div', { class: 'p-bar' }, buffered, fill, knob, hover);
  const time = h('span', { class: 'p-time' });
  const playBtn = h('button', { class: 'p-btn', type: 'button', title: '播放/暂停 (空格)', onclick: () => togglePlay() });
  const nextBtn = h('button', { class: 'p-btn', type: 'button', title: '下一集 (N)', onclick: () => playEpisode(p.episodeIndex + 1, 0) }, icon('next', 22));
  const epBtn = h('button', { class: 'p-btn text', type: 'button', onclick: () => togglePanel('episodes') }, icon('list', 20), '选集');
  // Always shown on WebKit: availability events don't fire reliably, and the picker lists whatever devices exist.
  const airBtn = h('button', { class: 'p-btn', type: 'button', title: 'AirPlay 投屏', hidden: !CAN_AIRPLAY, onclick: () => startAirPlay() }, icon('airplay', 22));
  const srcBtn = h('button', { class: 'p-btn text', type: 'button', onclick: () => togglePanel('sources') }, icon('refresh', 18), '换源');
  const volume = h('input', { class: 'p-volume', type: 'range', min: 0, max: 1, step: 0.05, value: Number(localStorage.getItem('ltv.volume') ?? 1), title: '音量 (↑/↓)' });
  const panel = h('aside', { class: 'p-panel' });
  const root = h('div', { class: 'player', tabindex: '-1' },
    video, spinner, bigPlay, banner, errorBox,
    h('div', { class: 'p-top' },
      h('button', { class: 'p-btn', type: 'button', title: '返回 (Esc)', onclick: () => close() }, icon('back', 24)),
      h('div', {}, titleEl, subEl)),
    h('div', { class: 'p-bottom' },
      bar,
      h('div', { class: 'p-controls' },
        h('button', { class: 'p-btn', type: 'button', title: '后退 10 秒 (←)', onclick: () => seekBy(-10) }, h('span', { class: 'p-skip' }, '-10')),
        playBtn,
        h('button', { class: 'p-btn', type: 'button', title: '前进 10 秒 (→)', onclick: () => seekBy(10) }, h('span', { class: 'p-skip' }, '+10')),
        nextBtn, time, h('span', { class: 'p-flex' }), epBtn, srcBtn, airBtn, volume,
        h('button', { class: 'p-btn', type: 'button', title: '全屏 (F)', onclick: () => toggleFullscreen() }, icon('expand', 20)))),
    panel);
  document.body.append(root);
  document.body.classList.add('playing');
  root.focus();
  video.volume = Number(volume.value);

  // —— controls visibility ——
  let idleTimer;
  const wake = () => {
    root.classList.add('awake');
    clearTimeout(idleTimer);
    idleTimer = setTimeout(() => { if (!video.paused && !p.panel) root.classList.remove('awake'); }, 3000);
  };
  root.addEventListener('mousemove', wake);
  root.addEventListener('click', (e) => { if (e.target === video) { togglePlay(); } wake(); });
  video.addEventListener('dblclick', () => toggleFullscreen());

  // —— painting ——
  function paintHeader() {
    const eps = episodes();
    titleEl.textContent = opts.title;
    subEl.textContent = [eps.length > 1 ? episodeLabel(p.episodeIndex, eps.length) : null, hit().sourceName].filter(Boolean).join(' · ');
    nextBtn.hidden = !(p.episodeIndex + 1 < eps.length);
    epBtn.hidden = eps.length <= 1;
  }
  function paintPlay() {
    playBtn.replaceChildren(icon(video.paused ? 'play' : 'pause', 26));
    bigPlay.hidden = !video.paused || !p.started || !!errorBox.textContent;
  }
  function paintTime() {
    const d = video.duration;
    const ratio = d > 0 ? video.currentTime / d : 0;
    fill.style.width = knob.style.left = `${ratio * 100}%`;
    if (d > 0 && video.buffered.length) buffered.style.width = `${(video.buffered.end(video.buffered.length - 1) / d) * 100}%`;
    time.textContent = d > 0 ? `${clock(video.currentTime) || '0:00'} / ${clock(d)}` : '';
  }
  function showBanner(text) {
    banner.textContent = text;
    banner.classList.toggle('show', !!text);
  }
  function paintPanel() {
    if (!p.panel) { panel.classList.remove('show'); return; }
    panel.classList.add('show');
    if (p.panel === 'episodes') {
      const eps = episodes();
      panel.replaceChildren(h('h3', {}, `选集（${eps.length}）`), h('div', { class: 'p-episodes' }, eps.map((_, i) => h('button', {
        class: `episode${i === p.episodeIndex ? ' current' : ''}`, type: 'button',
        onclick: () => { togglePanel(null); playEpisode(i, 0); },
      }, episodeLabel(i, eps.length)))));
      panel.querySelector('.current')?.scrollIntoView({ block: 'center' });
    } else {
      panel.replaceChildren(h('h3', {}, `换源（${p.candidates.length}）`), h('div', { class: 'p-sources' }, p.candidates.map((c, i) => h('button', {
        class: `source${i === p.index ? ' selected' : ''}${p.tried.has(hitId(c)) && i !== p.index ? ' failed' : ''}`, type: 'button',
        onclick: () => { togglePanel(null); switchTo(i, video.currentTime, '已切换到'); },
      }, h('span', { class: 'source-name' }, i === p.index ? icon('check', 16) : null, c.sourceName),
        h('span', { class: 'source-status' }, p.tried.has(hitId(c)) && i !== p.index ? '刚才播放失败' : c.remarks || '')))));
    }
  }
  function togglePanel(name) {
    p.panel = p.panel === name ? null : name;
    paintPanel();
    wake();
  }

  // —— playback ——
  function save(force = false) {
    if (!p.started || !Number.isFinite(video.duration)) return;
    const now = Date.now();
    if (!force && now - p.lastSave < SAVE_EVERY_MS) return;
    p.lastSave = now;
    const eps = episodes();
    const nearEnd = video.duration - video.currentTime < 5;
    history.record({
      title: opts.title, year: opts.year, pic: opts.pic, typeName: opts.typeName,
      sourceKey: hit().sourceKey, vodId: hit().vodId, sourceName: hit().sourceName,
      episodeIndex: p.episodeIndex, episodeCount: eps.length, episodeName: episodeLabel(p.episodeIndex, eps.length),
      position: nearEnd ? 0 : video.currentTime, duration: video.duration,
    });
  }

  function teardown() {
    clearTimeout(p.startupTimer);
    p.hls?.destroy();
    p.hls = null;
    video.removeAttribute('src');
    video.load();
  }

  async function load(position) {
    teardown();
    errorBox.textContent = '';
    errorBox.classList.remove('show');
    spinner.hidden = false;
    p.started = false;
    p.recovered = false;
    paintPlay();
    const current = hit();
    if (!p.details.get(hitId(current))) {
      try {
        p.details.set(hitId(current), await api.detail(current.vodId, sourceConfig(current)));
      } catch {
        return failover('详情加载失败');
      }
      if (hit() !== current) return;
    }
    const eps = episodes();
    if (!eps.length) return failover('没有剧集');
    if (p.episodeIndex >= eps.length) p.episodeIndex = eps.length - 1;
    paintHeader();
    if (p.panel) paintPanel();
    // AirPlay devices can't reach this computer's proxy, so they get the source's own URL (no ad filtering).
    const url = p.airplay ? eps[p.episodeIndex] : playableURL(eps[p.episodeIndex]);
    p.startupTimer = setTimeout(() => failover('加载超时'), STARTUP_TIMEOUT_MS);
    const begin = () => {
      if (position > 0) video.currentTime = position;
      video.play().catch(() => paintPlay());
    };
    if (window.Hls && Hls.isSupported() && !p.airplay) {
      const hls = new Hls({
        ...(filterAds ? { pLoader: adFreeLoader() } : {}),
        maxBufferLength: 60,
        fragLoadingMaxRetry: 4,
        manifestLoadingMaxRetry: 2,
        levelLoadingMaxRetry: 2,
      });
      p.hls = hls;
      hls.on(Hls.Events.MANIFEST_PARSED, begin);
      hls.on(Hls.Events.ERROR, (_, data) => {
        if (!data.fatal || p.hls !== hls) return;
        if (data.type === Hls.ErrorTypes.MEDIA_ERROR && !p.recovered) {
          p.recovered = true;
          hls.recoverMediaError();
          return;
        }
        failover(data.details || '播放出错');
      });
      hls.loadSource(url);
      hls.attachMedia(video);
    } else {
      video.src = url;
      video.addEventListener('loadedmetadata', begin, { once: true });
    }
  }

  /** The current source failed: try the next untried one, keeping episode and position. */
  function failover(reason) {
    if (!root.isConnected) return;
    const position = p.started ? video.currentTime : p.resumeAt ?? 0;
    p.tried.add(hitId(hit()));
    const next = p.candidates.findIndex((c, i) => i !== p.index && !p.tried.has(hitId(c)));
    console.warn('[LibreTV] source failed', hit().sourceName, reason);
    if (next < 0) {
      teardown();
      spinner.hidden = true;
      showBanner('');
      const eps = episodes();
      errorBox.replaceChildren(icon('alert', 56), h('h2', {}, '播放失败'),
        h('p', {}, `所有来源都无法播放${eps.length > 1 ? `「${episodeLabel(p.episodeIndex, eps.length)}」` : '这部影片'}。可能是片源暂时失效，或者网络拦截了视频服务器。`),
        h('div', { class: 'row' },
          p.episodeIndex + 1 < eps.length ? h('button', { class: 'btn secondary', type: 'button', onclick: () => { p.tried.clear(); playEpisode(p.episodeIndex + 1, 0); } }, '播放下一集') : null,
          h('button', { class: 'btn secondary', type: 'button', onclick: () => { p.tried.clear(); switchTo(p.index, position, ''); } }, '重试'),
          h('button', { class: 'btn primary', type: 'button', onclick: () => close() }, '返回')));
      errorBox.classList.add('show');
      paintPlay();
      return;
    }
    switchTo(next, position, `${hit().sourceName} 无法播放，正在切换到`);
  }

  function switchTo(index, position, message) {
    p.index = index;
    p.resumeAt = position;
    if (message) showBanner(`${message} ${hit().sourceName}…`);
    load(position);
  }

  function playEpisode(index, position) {
    const eps = episodes();
    if (index < 0 || index >= eps.length) return;
    save(true);
    p.episodeIndex = index;
    p.resumeAt = position;
    p.tried.clear();
    showBanner('');
    load(position);
  }

  /** Switches to native playback of the source URL at the same spot, then opens the AirPlay picker (must run in the click). */
  function startAirPlay() {
    const eps = episodes();
    if (!eps.length) return;
    if (!p.airplay) {
      p.airplay = true;
      const position = video.currentTime;
      clearTimeout(p.startupTimer);
      p.hls?.destroy();
      p.hls = null;
      video.src = eps[p.episodeIndex];
      video.addEventListener('loadedmetadata', () => {
        if (position > 0) video.currentTime = position;
        video.play().catch(() => {});
      }, { once: true });
    }
    video.webkitShowPlaybackTargetPicker();
  }

  const togglePlay = () => {
    if (!p.started) return;
    if (video.paused) video.play().catch(() => {});
    else video.pause();
  };
  const seekBy = (s) => {
    if (Number.isFinite(video.duration)) video.currentTime = Math.max(0, Math.min(video.duration - 1, video.currentTime + s));
    wake();
  };
  const toggleFullscreen = () => {
    if (document.fullscreenElement) document.exitFullscreen();
    else root.requestFullscreen?.().catch(() => {});
  };

  // —— events ——
  video.addEventListener('playing', () => {
    clearTimeout(p.startupTimer);
    spinner.hidden = true;
    if (!p.started) {
      p.started = true;
      setTimeout(() => showBanner(''), 2500);
      save(true);
    }
    paintPlay();
    wake();
  });
  video.addEventListener('waiting', () => { if (p.started) spinner.hidden = false; });
  video.addEventListener('canplay', () => { if (p.started) spinner.hidden = true; });
  video.addEventListener('pause', () => { paintPlay(); save(true); wake(); });
  video.addEventListener('play', paintPlay);
  video.addEventListener('timeupdate', () => { paintTime(); save(); });
  video.addEventListener('progress', paintTime);
  video.addEventListener('error', () => { if (!p.hls) failover('视频无法解码'); });
  video.addEventListener('ended', () => {
    save(true);
    if (autoplayNext && p.episodeIndex + 1 < episodes().length) {
      showBanner(`即将播放 ${episodeLabel(p.episodeIndex + 1, episodes().length)}`);
      playEpisode(p.episodeIndex + 1, 0);
    }
  });
  if (CAN_AIRPLAY) {
    video.addEventListener('webkitcurrentplaybacktargetiswirelesschanged', () => {
      const wireless = video.webkitCurrentPlaybackTargetIsWireless;
      root.classList.toggle('wireless', wireless);
      airBtn.classList.toggle('on', wireless);
      showBanner(wireless ? '已连接 AirPlay' : '');
    });
  }
  volume.addEventListener('input', () => {
    video.volume = Number(volume.value);
    video.muted = video.volume === 0;
    localStorage.setItem('ltv.volume', volume.value);
  });

  const seekFromPointer = (e) => {
    const r = bar.getBoundingClientRect();
    return Math.max(0, Math.min(1, (e.clientX - r.left) / r.width));
  };
  bar.addEventListener('pointermove', (e) => {
    if (!(video.duration > 0)) return;
    const ratio = seekFromPointer(e);
    hover.textContent = clock(ratio * video.duration) || '0:00';
    hover.style.left = `${ratio * 100}%`;
  });
  bar.addEventListener('pointerdown', (e) => {
    if (!(video.duration > 0)) return;
    bar.setPointerCapture(e.pointerId);
    const move = (ev) => { video.currentTime = seekFromPointer(ev) * video.duration; paintTime(); };
    move(e);
    bar.addEventListener('pointermove', move);
    bar.addEventListener('pointerup', () => bar.removeEventListener('pointermove', move), { once: true });
  });

  function onKey(e) {
    if (e.target instanceof HTMLInputElement && e.target.type !== 'range') return;
    const keys = {
      ' ': togglePlay, k: togglePlay, ArrowLeft: () => seekBy(-10), ArrowRight: () => seekBy(10),
      ArrowUp: () => { volume.value = Math.min(1, video.volume + 0.1); volume.dispatchEvent(new Event('input')); wake(); },
      ArrowDown: () => { volume.value = Math.max(0, video.volume - 0.1); volume.dispatchEvent(new Event('input')); wake(); },
      f: toggleFullscreen, n: () => playEpisode(p.episodeIndex + 1, 0),
      Escape: () => { if (p.panel) togglePanel(null); else if (!document.fullscreenElement) close(); },
    };
    const fn = keys[e.key] || keys[e.key.toLowerCase?.()];
    if (fn) { e.preventDefault(); fn(); }
  }
  document.addEventListener('keydown', onKey);
  window.addEventListener('beforeunload', () => save(true));
  window.addEventListener('hashchange', close);

  function close() {
    if (!root.isConnected) return;
    save(true);
    teardown();
    clearTimeout(idleTimer);
    document.removeEventListener('keydown', onKey);
    window.removeEventListener('hashchange', close);
    if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
    root.remove();
    document.body.classList.remove('playing');
    active = null;
    opts.onClose?.();
  }

  active = { close };
  p.resumeAt = opts.position;
  wake();
  load(opts.position || 0);
}
