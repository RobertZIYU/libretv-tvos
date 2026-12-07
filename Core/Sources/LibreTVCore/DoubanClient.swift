import Foundation

public struct DoubanItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var cover: String
    public var rating: String?
    public var isTV: Bool
    public var year: String?

    public init(id: String, title: String, cover: String, rating: String?, isTV: Bool, year: String? = nil) {
        self.id = id
        self.title = title
        self.cover = cover
        self.rating = rating
        self.isTV = isTV
        self.year = year
    }
}

public struct DoubanCategory: Hashable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case movie, tv }
    public var name: String
    public var kind: Kind
    public var tag: String
    public var id: String { "\(kind.rawValue):\(tag)" }

    public init(name: String, kind: Kind, tag: String) {
        self.name = name
        self.kind = kind
        self.tag = tag
    }

    public static let homeShelves: [DoubanCategory] = [
        .init(name: "热门电影", kind: .movie, tag: "热门"),
        .init(name: "热门剧集", kind: .tv, tag: "热门"),
        .init(name: "最新电影", kind: .movie, tag: "最新"),
        .init(name: "豆瓣高分", kind: .movie, tag: "豆瓣高分"),
        .init(name: "国产剧", kind: .tv, tag: "国产剧"),
        .init(name: "美剧", kind: .tv, tag: "美剧"),
        .init(name: "韩剧", kind: .tv, tag: "韩剧"),
        .init(name: "日本动画", kind: .tv, tag: "日本动画"),
        .init(name: "综艺", kind: .tv, tag: "综艺"),
        .init(name: "纪录片", kind: .tv, tag: "纪录片"),
    ]
}

/// Douban recommendations, called directly like LibreTV's server does (browser UA + douban Referer).
public struct DoubanClient: Sendable {
    public static let referer = "https://movie.douban.com/"
    let http: HTTPClient

    public init(http: HTTPClient = HTTPClient()) {
        self.http = http
    }

    public func recommend(_ category: DoubanCategory, pageStart: Int = 0, pageSize: Int = 24) async throws -> [DoubanItem] {
        var components = URLComponents(string: "https://movie.douban.com/j/search_subjects")!
        components.queryItems = [
            URLQueryItem(name: "type", value: category.kind.rawValue),
            URLQueryItem(name: "tag", value: category.tag),
            URLQueryItem(name: "sort", value: "recommend"),
            URLQueryItem(name: "page_limit", value: String(pageSize)),
            URLQueryItem(name: "page_start", value: String(pageStart)),
        ]
        let json = try await http.json(
            from: components.url!,
            headers: ["Referer": Self.referer, "Accept": "application/json"]
        )
        guard let subjects = (json as? [String: Any])?["subjects"] as? [[String: Any]] else {
            throw LibreTVError.invalidResponse("豆瓣推荐获取失败")
        }
        return subjects.compactMap { s in
            guard let id = CMSParser.string(s["id"]), let title = CMSParser.string(s["title"]) else { return nil }
            let rate = CMSParser.string(s["rate"])
            return DoubanItem(
                id: id,
                title: title,
                cover: CMSParser.string(s["cover"]) ?? "",
                rating: rate == "0" ? nil : rate,
                isTV: category.kind == .tv
            )
        }
    }
}

extension DoubanClient {
    public struct Subject: Hashable, Sendable {
        public var id: String
        public var title: String
        public var year: String?
    }

    /// Douban's search-box suggestions; used to find the Douban subject behind a source's title.
    public func suggest(_ query: String) async throws -> [Subject] {
        var components = URLComponents(string: "https://movie.douban.com/j/subject_suggest")!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        let json = try await http.json(from: components.url!, headers: ["Referer": Self.referer])
        return (json as? [[String: Any]] ?? []).compactMap { item in
            guard let id = CMSParser.string(item["id"]), let title = CMSParser.string(item["title"]) else { return nil }
            return Subject(id: id, title: title, year: CMSParser.string(item["year"]))
        }
    }

    /// 「喜欢这部的人也喜欢」 from Douban's mobile API. The movie path redirects to the tv path for series.
    public func recommendations(subjectID: String, count: Int = 12) async throws -> [DoubanItem] {
        guard let url = URL(string: "https://m.douban.com/rexxar/api/v2/movie/\(subjectID)/recommendations?count=\(count)") else { return [] }
        let json = try await http.json(from: url, headers: ["Referer": "https://m.douban.com/movie/"])
        return (json as? [[String: Any]] ?? []).compactMap { item in
            guard let id = CMSParser.string(item["id"]), let title = CMSParser.string(item["title"]) else { return nil }
            let pic = item["pic"] as? [String: Any]
            let rating = (item["rating"] as? [String: Any])?["value"] as? NSNumber
            return DoubanItem(
                id: id,
                title: title,
                cover: CMSParser.string(pic?["normal"]) ?? CMSParser.string(pic?["large"]) ?? "",
                rating: rating.flatMap { $0.doubleValue > 0 ? String(format: "%.1f", $0.doubleValue) : nil },
                isTV: CMSParser.string(item["type"]) == "tv"
            )
        }
    }

    /// Titles similar to `title`: match it to a Douban subject (same title, preferring the same year), then fetch recommendations.
    public func similar(toTitle title: String, year: String?) async throws -> [DoubanItem] {
        let target = TitleMatching.normalize(title)
        let subjects = try await suggest(title)
        let sameTitle = subjects.filter { TitleMatching.normalize($0.title) == target }
        guard let subject = sameTitle.first(where: { year != nil && $0.year == year }) ?? sameTitle.first ?? subjects.first else {
            return []
        }
        return try await recommendations(subjectID: subject.id)
    }
}

/// Imports a LibreTV deployment's preset sources (`DEFAULT_SOURCES`) and subscriptions (`DEFAULT_SUBSCRIPTIONS`)
/// from its public `/api/status` endpoint, then resolves the subscriptions into sources.
public struct LibreTVServerImporter: Sendable {
    private let http: HTTPClient

    public init(http: HTTPClient = HTTPClient()) {
        self.http = http
    }

    public struct Result: Sendable {
        public var sources: [VodSource]
        public var subscriptionURLs: [String]
        public var failedSubscriptions: [String]
    }

    public func importSources(from serverURL: String) async throws -> Result {
        var base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.lowercased().hasPrefix("http") { base = "https://" + base }
        guard let root = SourceURL.normalize(base), let statusURL = URL(string: root + "/api/status") else {
            throw LibreTVError.invalidURL(serverURL)
        }
        guard let status = try await http.json(from: statusURL) as? [String: Any] else {
            throw LibreTVError.invalidResponse("这不是 LibreTV 服务器（/api/status 无效）")
        }
        var sources = (try? SourceListParser.parse(json: status["defaultSources"] ?? []).sources) ?? []
        let subscriptionURLs = (status["defaultSubscriptions"] as? [Any] ?? []).compactMap { entry -> String? in
            SourceURL.normalize((entry as? [String: Any])?["url"] ?? entry)
        }
        var failed: [String] = []
        for url in subscriptionURLs {
            do {
                sources += try await subscription(url).sources
            } catch {
                failed.append(url)
            }
        }
        var seen = Set<String>()
        sources = sources.filter { seen.insert($0.url).inserted }
        if sources.isEmpty {
            throw LibreTVError.invalidResponse("服务器没有预置点播源（DEFAULT_SOURCES / DEFAULT_SUBSCRIPTIONS 为空）")
        }
        return Result(sources: sources, subscriptionURLs: subscriptionURLs, failedSubscriptions: failed)
    }

    /// Fetches a LibreTV-SourceList JSON or TVBox config URL.
    public func subscription(_ url: String) async throws -> SourceListPayload {
        guard let normalized = SourceURL.normalize(url, trimTrailingSlash: false), let target = URL(string: normalized) else {
            throw LibreTVError.invalidURL(url)
        }
        let data = try await http.data(from: target, timeout: 12)
        return try SourceListParser.parse(data)
    }
}
