// Title normalization, season parsing and cross-source grouping, ported from the tvOS app's LibreTVCore.

/** Lowercase without whitespace, punctuation or symbols: 「摔跤吧!爸爸」 equals 「摔跤吧！爸爸」. */
export const normalize = (s) => (s || '').toLowerCase().replace(/[\p{P}\p{S}\p{Z}\p{Cc}\s]/gu, '');

const CHINESE_DIGITS = '零一二三四五六七八九';

function chineseNumber(raw) {
  const value = raw.replace(/两/g, '二');
  const digit = (c) => CHINESE_DIGITS.indexOf(c);
  if (value.length === 1 && digit(value) > 0) return digit(value);
  const parts = value.split('十');
  if (parts.length !== 2 || parts[0].length > 1 || parts[1].length > 1) return null;
  const tens = parts[0] ? digit(parts[0]) : 1;
  const units = parts[1] ? digit(parts[1]) : 0;
  return tens < 0 || units < 0 ? null : tens * 10 + units;
}

/** 「庆余年第二季」 → {base: 「庆余年」, number: 2}; a bare trailing number needs a space before it. */
export function seasonInfo(title) {
  const t = (title || '').trim();
  const m = t.match(/^(.*?)\s*第\s*([1-9]\d?|[一二两三四五六七八九十]{1,3})\s*季.*$/) || t.match(/^(.*?)\s+([1-9]\d?)$/);
  if (!m || !normalize(m[1])) return null;
  const number = /^\d+$/.test(m[2]) ? Number(m[2]) : chineseNumber(m[2]);
  return number ? { base: m[1].trim(), number } : null;
}

/** Film sequels written without a space: 「流浪地球2」 → {base: 「流浪地球」, number: 2}. */
export function sequelInfo(title) {
  const m = (title || '').trim().match(/^(.*?)(\d{1,2})$/);
  if (!m || Number(m[2]) === 0) return null;
  if (normalize(m[1]).replace(/\d/g, '').length < 2) return null;
  return { base: m[1], number: Number(m[2]) };
}

export const seriesBase = (title) => seasonInfo(title)?.base ?? sequelInfo(title)?.base ?? title;

const validYear = (y) => (/^\d{4}$/.test(y || '') && Number(y) >= 1900 && Number(y) <= 2100 ? y : null);

export const hitId = (hit) => `${hit.sourceKey}|${hit.vodId}`;

/** Merges hits of the same title (and year when known) across sources; exact title matches first, then most sources. */
export function group(hits, query) {
  const order = [];
  const groups = new Map();
  const seen = new Set();
  for (const hit of hits) {
    if (seen.has(hitId(hit))) continue;
    seen.add(hitId(hit));
    const year = validYear(hit.year);
    const key = year ? `${normalize(hit.name)}|${year}` : normalize(hit.name);
    if (!groups.has(key)) {
      order.push(key);
      groups.set(key, { key, title: hit.name, year, typeName: hit.typeName, pic: hit.pic, hits: [] });
    }
    const g = groups.get(key);
    g.hits.push(hit);
    g.pic ||= hit.pic;
    g.typeName ||= hit.typeName;
  }
  // A yearless group folds into the only same-title group that has a year.
  for (const key of order) {
    const g = groups.get(key);
    if (!g || g.year) continue;
    const siblings = order.filter((k) => k.startsWith(`${key}|`) && groups.has(k));
    if (siblings.length !== 1) continue;
    const target = groups.get(siblings[0]);
    target.hits.push(...g.hits);
    target.pic ||= g.pic;
    groups.delete(key);
  }
  const exact = normalize(query);
  return order
    .filter((k) => groups.has(k))
    .map((k, i) => ({ g: groups.get(k), i }))
    .sort((a, b) => {
      const ae = normalize(a.g.title) === exact, be = normalize(b.g.title) === exact;
      if (ae !== be) return ae ? -1 : 1;
      if (a.g.hits.length !== b.g.hits.length) return b.g.hits.length - a.g.hits.length;
      return a.i - b.i;
    })
    .map(({ g }) => g);
}

const SERIES_JUNK = ['解说', '预告', '花絮', '片段', '彩蛋', '速看', '精编', '抢先看'];

/** Other seasons of the same series, in season order; clips and spin-offs excluded. */
export function seriesEntries(groups, currentTitle) {
  const base = normalize(seriesBase(currentTitle));
  const current = normalize(currentTitle);
  if (!base) return [];
  const entries = [];
  for (const g of groups) {
    const n = normalize(g.title);
    if (n === current || SERIES_JUNK.some((j) => g.title.includes(j))) continue;
    let season = null;
    if (n === base) season = 1;
    const s = seasonInfo(g.title);
    if (season === null && s && normalize(s.base) === base) season = s.number;
    const q = sequelInfo(g.title);
    if (season === null && q && normalize(q.base) === base) season = q.number;
    if (season !== null) entries.push({ season, g });
  }
  return entries.sort((a, b) => a.season - b.season || (a.g.year || '').localeCompare(b.g.year || '')).map((e) => e.g);
}

export const episodeLabel = (index, count) => (count === 1 ? '正片' : `第${index + 1}集`);
