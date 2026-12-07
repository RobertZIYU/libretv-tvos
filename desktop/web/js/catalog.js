// Channels and filters for the 片库 page, backed by Douban's filterable recommend API (the one behind 豆瓣「选影视」).
// 类型/地区 go in selected_categories; every chosen value also goes in tags, which is what actually filters.
import { api } from './api.js';

const YEARS = ['2026', '2025', '2024', '2023', '2022', '2021', '2020', '2019', '2010年代', '2000年代', '90年代', '80年代', '70年代', '60年代', '更早'];
const MOVIE_GENRES = ['喜剧', '爱情', '动作', '科幻', '动画', '悬疑', '犯罪', '惊悚', '冒险', '音乐', '历史', '奇幻', '恐怖', '战争', '传记', '歌舞', '武侠', '灾难', '西部', '纪录片', '短片'];
const MOVIE_REGIONS = ['华语', '欧美', '韩国', '日本', '中国大陆', '美国', '中国香港', '中国台湾', '英国', '法国', '德国', '意大利', '西班牙', '印度', '泰国', '俄罗斯', '加拿大', '澳大利亚'];
const TV_GENRES = ['喜剧', '爱情', '悬疑', '武侠', '古装', '家庭', '犯罪', '科幻', '恐怖', '历史', '战争', '动作', '冒险', '传记', '剧情', '奇幻', '惊悚', '灾难', '歌舞', '音乐'];
const TV_REGIONS = ['华语', '欧美', '国外', '韩国', '日本', '中国大陆', '中国香港', '美国', '英国', '泰国', '中国台湾', '意大利', '法国', '德国', '西班牙', '印度'];
const PLATFORMS = ['腾讯视频', '爱奇艺', '优酷', '湖南卫视', 'Netflix', 'HBO', 'BBC', 'NHK', 'CBS', 'NBC', 'tvN'];

/** Each channel: Douban kind, fixed categories, and the filter rows it offers. */
export const CHANNELS = {
  movie: { name: '电影', kind: 'movie', tag: '电影', fixed: {}, genres: MOVIE_GENRES, regions: MOVIE_REGIONS },
  tv: { name: '剧集', kind: 'tv', tag: '电视剧', fixed: { 形式: '电视剧' }, genres: TV_GENRES, regions: TV_REGIONS, platforms: PLATFORMS },
  show: { name: '综艺', kind: 'tv', tag: '综艺', fixed: { 形式: '综艺' }, genres: ['真人秀', '脱口秀', '音乐', '歌舞'], regions: TV_REGIONS, platforms: PLATFORMS },
  anime: { name: '动画', kind: 'tv', tag: '动画', fixed: { 类型: '动画' }, regions: ['日本', '中国大陆', '美国', '韩国', '欧美', '国外'] },
  doc: { name: '纪录片', kind: 'movie', tag: '纪录片', fixed: { 类型: '纪录片' }, regions: MOVIE_REGIONS },
};

export const SORTS = [['T', '综合排序'], ['U', '近期热度'], ['R', '最新上映'], ['S', '高分优先']];

export function filterRows(channel) {
  const c = CHANNELS[channel];
  return [
    c.genres && ['genre', '类型', c.genres],
    c.regions && ['region', '地区', c.regions],
    ['year', '年代', YEARS],
    c.platforms && ['platform', '平台', c.platforms],
  ].filter(Boolean);
}

/** Where each home shelf leads. */
export const SHELF_LINKS = {
  '热门电影': { c: 'movie', sort: 'U' },
  '热门剧集': { c: 'tv', sort: 'U' },
  '最新电影': { c: 'movie', sort: 'R' },
  '豆瓣高分': { c: 'movie', sort: 'S' },
  '国产剧': { c: 'tv', region: '中国大陆', sort: 'U' },
  '美剧': { c: 'tv', region: '美国', sort: 'U' },
  '韩剧': { c: 'tv', region: '韩国', sort: 'U' },
  '日本动画': { c: 'anime', region: '日本', sort: 'U' },
  '综艺': { c: 'show', sort: 'U' },
  '纪录片': { c: 'doc', sort: 'U' },
};

/** Home rows added below the classic ones as the page scrolls; mirrors HomeShelf.extra in the Apple apps. */
export const EXTRA_SHELVES = [
  ['高分科幻', { c: 'movie', sort: 'S', genre: '科幻' }], ['悬疑电影', { c: 'movie', sort: 'U', genre: '悬疑' }],
  ['动作大片', { c: 'movie', sort: 'U', genre: '动作' }], ['喜剧电影', { c: 'movie', sort: 'U', genre: '喜剧' }],
  ['爱情电影', { c: 'movie', sort: 'U', genre: '爱情' }], ['犯罪电影', { c: 'movie', sort: 'S', genre: '犯罪' }],
  ['恐怖电影', { c: 'movie', sort: 'U', genre: '恐怖' }], ['战争电影', { c: 'movie', sort: 'S', genre: '战争' }],
  ['动画电影', { c: 'movie', sort: 'S', genre: '动画' }], ['华语电影', { c: 'movie', sort: 'U', region: '华语' }],
  ['欧美电影', { c: 'movie', sort: 'U', region: '欧美' }], ['韩国电影', { c: 'movie', sort: 'U', region: '韩国' }],
  ['日本电影', { c: 'movie', sort: 'U', region: '日本' }], ['港片经典', { c: 'movie', sort: 'S', region: '中国香港' }],
  ['2026 新片', { c: 'movie', sort: 'U', year: '2026' }], ['2025 好片', { c: 'movie', sort: 'S', year: '2025' }],
  ['90 年代经典', { c: 'movie', sort: 'S', year: '90年代' }], ['悬疑剧', { c: 'tv', sort: 'U', genre: '悬疑' }],
  ['古装剧', { c: 'tv', sort: 'U', genre: '古装' }], ['高分剧集', { c: 'tv', sort: 'S' }],
  ['日剧', { c: 'tv', sort: 'U', region: '日本' }], ['英剧', { c: 'tv', sort: 'U', region: '英国' }],
  ['港剧', { c: 'tv', sort: 'U', region: '中国香港' }], ['台剧', { c: 'tv', sort: 'U', region: '中国台湾' }],
  ['泰剧', { c: 'tv', sort: 'U', region: '泰国' }], ['Netflix 剧集', { c: 'tv', sort: 'U', platform: 'Netflix' }],
  ['HBO 剧集', { c: 'tv', sort: 'S', platform: 'HBO' }], ['真人秀', { c: 'show', sort: 'U', genre: '真人秀' }],
  ['脱口秀', { c: 'show', sort: 'U', genre: '脱口秀' }], ['国产动画', { c: 'anime', sort: 'U', region: '中国大陆' }],
  ['高分动画', { c: 'anime', sort: 'S' }], ['高分纪录片', { c: 'doc', sort: 'S' }],
];

/** One page of results: {items: [{id, title, cover, rating, year}], total}. */
export async function browse({ c, genre, region, year, platform, sort }, start, count = 30) {
  const channel = CHANNELS[c] || CHANNELS.movie;
  const selected = { ...channel.fixed };
  if (genre) selected['类型'] = genre;
  if (region) selected['地区'] = region;
  // Without a tag Douban returns its 8-item homepage feed, so the channel's own tag stands in for an unset 类型.
  const tags = [genre || channel.tag, region, year, platform].filter(Boolean);
  const params = new URLSearchParams({
    refresh: '0', start: String(start), count: String(count),
    selected_categories: JSON.stringify(selected), uncollect: 'false',
    sort: sort || 'T', tags: tags.join(','),
  });
  const data = await api.doubanJSON(`https://m.douban.com/rexxar/api/v2/${channel.kind}/recommend?${params}`);
  const items = (data.items || [])
    .filter((x) => (x.type === 'movie' || x.type === 'tv') && x.title)
    .map((x) => ({
      id: x.id,
      title: x.title,
      cover: x.pic?.normal || x.pic?.large,
      rating: x.rating?.value ? x.rating.value.toFixed(1) : null,
      year: x.year,
    }));
  return { items, total: data.total || 0, fetched: (data.items || []).length };
}
