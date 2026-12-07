import Foundation

/// Channels and filters for the category pages, backed by Douban's filterable recommend API (the one behind
/// 豆瓣「选影视」). Mirrors desktop/web/js/catalog.js so every platform offers the same categories.
public struct DoubanChannel: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: DoubanCategory.Kind
    /// Stands in for an unset 类型: without any tag Douban returns its 8-item homepage feed.
    public var tag: String
    public var fixed: [String: String]
    public var genres: [String]
    public var regions: [String]
    public var platforms: [String]

    static let years = ["2026", "2025", "2024", "2023", "2022", "2021", "2020", "2019", "2010年代", "2000年代", "90年代", "80年代", "70年代", "60年代", "更早"]
    static let movieGenres = ["喜剧", "爱情", "动作", "科幻", "动画", "悬疑", "犯罪", "惊悚", "冒险", "音乐", "历史", "奇幻", "恐怖", "战争", "传记", "歌舞", "武侠", "灾难", "西部", "纪录片", "短片"]
    static let movieRegions = ["华语", "欧美", "韩国", "日本", "中国大陆", "美国", "中国香港", "中国台湾", "英国", "法国", "德国", "意大利", "西班牙", "印度", "泰国", "俄罗斯", "加拿大", "澳大利亚"]
    static let tvGenres = ["喜剧", "爱情", "悬疑", "武侠", "古装", "家庭", "犯罪", "科幻", "恐怖", "历史", "战争", "动作", "冒险", "传记", "剧情", "奇幻", "惊悚", "灾难", "歌舞", "音乐"]
    static let tvRegions = ["华语", "欧美", "国外", "韩国", "日本", "中国大陆", "中国香港", "美国", "英国", "泰国", "中国台湾", "意大利", "法国", "德国", "西班牙", "印度"]
    static let platformNames = ["腾讯视频", "爱奇艺", "优酷", "湖南卫视", "Netflix", "HBO", "BBC", "NHK", "CBS", "NBC", "tvN"]

    public static let all: [DoubanChannel] = [
        .init(id: "movie", name: "电影", kind: .movie, tag: "电影", fixed: [:], genres: movieGenres, regions: movieRegions, platforms: []),
        .init(id: "tv", name: "剧集", kind: .tv, tag: "电视剧", fixed: ["形式": "电视剧"], genres: tvGenres, regions: tvRegions, platforms: platformNames),
        .init(id: "show", name: "综艺", kind: .tv, tag: "综艺", fixed: ["形式": "综艺"], genres: ["真人秀", "脱口秀", "音乐", "歌舞"], regions: tvRegions, platforms: platformNames),
        .init(id: "anime", name: "动画", kind: .tv, tag: "动画", fixed: ["类型": "动画"], genres: [], regions: ["日本", "中国大陆", "美国", "韩国", "欧美", "国外"], platforms: []),
        .init(id: "doc", name: "纪录片", kind: .movie, tag: "纪录片", fixed: ["类型": "纪录片"], genres: [], regions: movieRegions, platforms: []),
    ]

    public static func named(_ id: String) -> DoubanChannel { all.first { $0.id == id } ?? all[0] }

    public enum Filter: String, CaseIterable, Sendable {
        case genre = "类型", region = "地区", year = "年代", platform = "平台"
    }

    /// The filter rows this channel offers, with their values.
    public var filters: [(Filter, [String])] {
        [(.genre, genres), (.region, regions), (.year, Self.years), (.platform, platforms)].filter { !$0.1.isEmpty }
    }
}

public struct DoubanBrowseQuery: Hashable, Codable, Sendable {
    public enum Sort: String, CaseIterable, Codable, Sendable {
        case relevance = "T", hot = "U", newest = "R", rating = "S"
        public var name: String {
            switch self {
            case .relevance: "综合排序"
            case .hot: "近期热度"
            case .newest: "最新上映"
            case .rating: "高分优先"
            }
        }
    }

    public var channel: String
    public var sort: Sort
    public var filters: [String: String]

    public init(channel: String = "movie", sort: Sort = .relevance, filters: [String: String] = [:]) {
        self.channel = channel
        self.sort = sort
        self.filters = filters
    }

    public subscript(filter: DoubanChannel.Filter) -> String? {
        get { filters[filter.rawValue] }
        set { filters[filter.rawValue] = newValue }
    }

    /// 类型/地区 go in selected_categories; every chosen value also goes in tags, which is what actually filters.
    public func url(start: Int, count: Int) -> URL? {
        let channel = DoubanChannel.named(channel)
        var selected = channel.fixed
        if let genre = self[.genre] { selected["类型"] = genre }
        if let region = self[.region] { selected["地区"] = region }
        let tags = [self[.genre] ?? channel.tag, self[.region], self[.year], self[.platform]].compactMap { $0 }
        guard let json = try? JSONSerialization.data(withJSONObject: selected, options: [.sortedKeys]) else { return nil }
        var components = URLComponents(string: "https://m.douban.com/rexxar/api/v2/\(channel.kind.rawValue)/recommend")
        components?.queryItems = [
            URLQueryItem(name: "refresh", value: "0"),
            URLQueryItem(name: "start", value: String(start)),
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "selected_categories", value: String(decoding: json, as: UTF8.self)),
            URLQueryItem(name: "uncollect", value: "false"),
            URLQueryItem(name: "sort", value: sort.rawValue),
            URLQueryItem(name: "tags", value: tags.joined(separator: ",")),
        ]
        return components?.url
    }
}

extension DoubanClient {
    public struct BrowsePage: Sendable {
        public var items: [DoubanItem]
        /// Items Douban sent before filtering; zero means the list has ended.
        public var fetched: Int
        public var total: Int
    }

    public func browse(_ query: DoubanBrowseQuery, start: Int, count: Int = 30) async throws -> BrowsePage {
        guard let url = query.url(start: start, count: count) else { throw LibreTVError.invalidResponse("豆瓣分类参数无效") }
        let json = try await http.json(from: url, headers: ["Referer": "https://m.douban.com/movie/"])
        guard let object = json as? [String: Any], let raw = object["items"] as? [[String: Any]] else {
            throw LibreTVError.invalidResponse("豆瓣分类获取失败")
        }
        let items = raw.compactMap { item -> DoubanItem? in
            let type = CMSParser.string(item["type"])
            guard type == "movie" || type == "tv", let id = CMSParser.string(item["id"]), let title = CMSParser.string(item["title"]) else { return nil }
            let pic = item["pic"] as? [String: Any]
            let rating = (item["rating"] as? [String: Any])?["value"] as? NSNumber
            return DoubanItem(
                id: id,
                title: title,
                cover: CMSParser.string(pic?["normal"]) ?? CMSParser.string(pic?["large"]) ?? "",
                rating: rating.flatMap { $0.doubleValue > 0 ? String(format: "%.1f", $0.doubleValue) : nil },
                isTV: type == "tv",
                year: CMSParser.string(item["year"])
            )
        }
        return BrowsePage(items: items, fetched: raw.count, total: (object["total"] as? NSNumber)?.intValue ?? 0)
    }
}

/// Which search hits are the Douban title itself, for checking what quality the user's sources have it in.
public enum QualityMatching {
    /// Same normalized title; when both sides know the year it must agree within one (release vs. upload year).
    public static func hits(_ hits: [SearchHit], matching title: String, year: String?) -> [SearchHit] {
        let target = TitleMatching.normalize(title)
        let wanted = year.flatMap { Int($0.prefix(4)) }
        return hits.filter { hit in
            guard TitleMatching.normalize(hit.name) == target else { return false }
            guard let wanted, let actual = hit.year.flatMap({ Int($0.prefix(4)) }), actual > 1900 else { return true }
            return abs(actual - wanted) <= 1
        }
    }

    /// 1080P and up counts as high definition (some 1080P encodes are a little short, e.g. 1040 lines).
    public static func isHighDefinition(_ height: Int) -> Bool { height >= 1000 }
}

/// A row on the home page: one of the classic Douban tags, or a filtered category.
public struct HomeShelf: Hashable, Identifiable, Sendable {
    public enum Source: Hashable, Sendable {
        case tag(DoubanCategory)
        case browse(DoubanBrowseQuery)
    }

    public var name: String
    public var source: Source
    public var id: String { name }

    public static let core: [HomeShelf] = DoubanCategory.homeShelves.map { HomeShelf(name: $0.name, source: .tag($0)) }

    /// Added below the core rows as the page scrolls; mirrors EXTRA_SHELVES in desktop/web/js/catalog.js.
    public static let extra: [HomeShelf] = {
        func row(_ name: String, _ channel: String, _ sort: DoubanBrowseQuery.Sort, _ filters: [DoubanChannel.Filter: String] = [:]) -> HomeShelf {
            var query = DoubanBrowseQuery(channel: channel, sort: sort)
            for (filter, value) in filters { query[filter] = value }
            return HomeShelf(name: name, source: .browse(query))
        }
        return [
            row("高分科幻", "movie", .rating, [.genre: "科幻"]),
            row("悬疑电影", "movie", .hot, [.genre: "悬疑"]),
            row("动作大片", "movie", .hot, [.genre: "动作"]),
            row("喜剧电影", "movie", .hot, [.genre: "喜剧"]),
            row("爱情电影", "movie", .hot, [.genre: "爱情"]),
            row("犯罪电影", "movie", .rating, [.genre: "犯罪"]),
            row("恐怖电影", "movie", .hot, [.genre: "恐怖"]),
            row("战争电影", "movie", .rating, [.genre: "战争"]),
            row("动画电影", "movie", .rating, [.genre: "动画"]),
            row("华语电影", "movie", .hot, [.region: "华语"]),
            row("欧美电影", "movie", .hot, [.region: "欧美"]),
            row("韩国电影", "movie", .hot, [.region: "韩国"]),
            row("日本电影", "movie", .hot, [.region: "日本"]),
            row("港片经典", "movie", .rating, [.region: "中国香港"]),
            row("2026 新片", "movie", .hot, [.year: "2026"]),
            row("2025 好片", "movie", .rating, [.year: "2025"]),
            row("90 年代经典", "movie", .rating, [.year: "90年代"]),
            row("悬疑剧", "tv", .hot, [.genre: "悬疑"]),
            row("古装剧", "tv", .hot, [.genre: "古装"]),
            row("高分剧集", "tv", .rating),
            row("日剧", "tv", .hot, [.region: "日本"]),
            row("英剧", "tv", .hot, [.region: "英国"]),
            row("港剧", "tv", .hot, [.region: "中国香港"]),
            row("台剧", "tv", .hot, [.region: "中国台湾"]),
            row("泰剧", "tv", .hot, [.region: "泰国"]),
            row("Netflix 剧集", "tv", .hot, [.platform: "Netflix"]),
            row("HBO 剧集", "tv", .rating, [.platform: "HBO"]),
            row("真人秀", "show", .hot, [.genre: "真人秀"]),
            row("脱口秀", "show", .hot, [.genre: "脱口秀"]),
            row("国产动画", "anime", .hot, [.region: "中国大陆"]),
            row("高分动画", "anime", .rating),
            row("高分纪录片", "doc", .rating),
        ]
    }()

    /// This launch's rows: the core ones in a fresh order, then the extra ones shuffled, so each open looks different.
    public static func lineup<G: RandomNumberGenerator>(using generator: inout G) -> [HomeShelf] {
        core.shuffled(using: &generator) + extra.shuffled(using: &generator)
    }

    /// Where a row's deeper page for fresh picks starts: one to three pages in.
    public static func freshStart<G: RandomNumberGenerator>(pageSize: Int, using generator: inout G) -> Int {
        pageSize * Int.random(in: 1...3, using: &generator)
    }

    /// The top of a row in a new order with about a third of it swapped for titles from deeper in the list.
    public static func mix<G: RandomNumberGenerator>(top: [DoubanItem], deeper: [DoubanItem], using generator: inout G) -> [DoubanItem] {
        var seen = Set(top.map(\.id))
        let fresh = deeper.filter { seen.insert($0.id).inserted }.shuffled(using: &generator).prefix(top.count / 3)
        var result = Array(top.shuffled(using: &generator).dropLast(fresh.count))
        for item in fresh { result.insert(item, at: Int.random(in: 0...result.count, using: &generator)) }
        return result
    }
}

extension DoubanClient {
    /// One page of a home row.
    public func items(for shelf: HomeShelf, start: Int, count: Int = 24) async throws -> [DoubanItem] {
        switch shelf.source {
        case .tag(let category): try await recommend(category, pageStart: start, pageSize: count)
        case .browse(let query): try await browse(query, start: start, count: count).items
        }
    }
}
