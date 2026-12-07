import Foundation

public struct SourceSearchOutcome: Sendable {
    public var source: VodSource
    public var hits: [SearchHit]
    public var error: String?
    public var elapsed: TimeInterval
}

/// Talks to Apple CMS collection APIs directly (tvOS has no CORS, so no proxy server is needed).
public struct CMSClient: Sendable {
    public var maxPages: Int
    public var sourceTimeout: TimeInterval
    private let http: HTTPClient

    public init(http: HTTPClient = HTTPClient(), maxPages: Int = 3, sourceTimeout: TimeInterval = 10) {
        self.http = http
        self.maxPages = maxPages
        self.sourceTimeout = sourceTimeout
    }

    private static let jsonHeaders = ["Accept": "application/json"]

    /// Searches one source: page 1 first, then further pages in parallel up to `maxPages`, all under one deadline.
    public func search(_ query: String, in source: VodSource) async throws -> [SearchHit] {
        let maxPages = maxPages
        let http = http
        return try await withDeadline(seconds: sourceTimeout) {
            let first = try await Self.fetchPage(query, page: 1, source: source, http: http)
            let pageCount = min(first.pageCount, maxPages)
            guard pageCount > 1 else { return first.hits }
            let rest = await withTaskGroup(of: (Int, [SearchHit]).self) { group in
                for page in 2...pageCount {
                    group.addTask {
                        let hits = (try? await Self.fetchPage(query, page: page, source: source, http: http).hits) ?? []
                        return (page, hits)
                    }
                }
                var pages: [(Int, [SearchHit])] = []
                for await page in group { pages.append(page) }
                return pages.sorted { $0.0 < $1.0 }.flatMap(\.1)
            }
            return first.hits + rest
        }
    }

    private static func fetchPage(
        _ query: String, page: Int, source: VodSource, http: HTTPClient
    ) async throws -> (hits: [SearchHit], pageCount: Int) {
        guard let url = apiURL(source.url, [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "wd", value: query),
            URLQueryItem(name: "pg", value: String(page)),
        ]) else { throw LibreTVError.invalidURL(source.url) }
        let json = try await http.json(from: url, headers: jsonHeaders)
        return try CMSParser.parseSearchList(json, source: source)
    }

    /// Searches every source concurrently and yields each source's outcome as soon as it settles,
    /// so fast sources show results without waiting for slow ones.
    public func searchAll(_ query: String, sources: [VodSource], filterAdult: Bool) -> AsyncStream<SourceSearchOutcome> {
        AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: SourceSearchOutcome.self) { group in
                    for source in sources {
                        group.addTask {
                            let start = Date()
                            do {
                                var hits = try await search(query, in: source)
                                if filterAdult { hits.removeAll { CMSParser.isAdultContent($0.typeName) } }
                                hits = TitleMatching.filterRelevant(hits, query: query)
                                return SourceSearchOutcome(source: source, hits: hits, error: nil, elapsed: Date().timeIntervalSince(start))
                            } catch {
                                return SourceSearchOutcome(
                                    source: source, hits: [], error: error.localizedDescription,
                                    elapsed: Date().timeIntervalSince(start)
                                )
                            }
                        }
                    }
                    for await outcome in group {
                        continuation.yield(outcome)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Fetches play URLs: the list API first, then the detail-page HTML for sources that need it.
    public func detail(vodId: String, source: VodSource) async throws -> VideoDetail {
        guard let url = Self.apiURL(source.url, [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "ids", value: vodId),
        ]) else { throw LibreTVError.invalidURL(source.url) }

        var detail: VideoDetail?
        if let json = try? await http.json(from: url, headers: Self.jsonHeaders, timeout: 10) {
            detail = try? CMSParser.parseDetail(json)
        }
        if let detail, !detail.episodes.isEmpty { return detail }

        let detailRoot = (source.detail ?? URL(string: source.url).flatMap(Self.origin) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard detailRoot.hasPrefix("http"),
              vodId.range(of: #"^[\w-]+$"#, options: .regularExpression) != nil,
              let pageURL = URL(string: "\(detailRoot)/index.php/vod/detail/id/\(vodId).html") else {
            throw LibreTVError.noPlayableEpisodes
        }
        let html = try await http.text(from: pageURL, timeout: 10)
        let episodes = CMSParser.parseDetailPageHTML(html)
        guard !episodes.isEmpty else { throw LibreTVError.noPlayableEpisodes }
        var result = detail ?? VideoDetail(episodes: [])
        result.episodes = episodes
        return result
    }

    static func apiURL(_ base: String, _ items: [URLQueryItem]) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        components.queryItems = (components.queryItems ?? []) + items
        return components.url
    }

    static func origin(_ url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        return url.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
    }
}

extension VideoDetail {
    public init(episodes: [Episode]) {
        self.init(
            title: nil, cover: nil, desc: nil, typeName: nil, year: nil, area: nil,
            director: nil, actor: nil, remarks: nil, episodes: episodes
        )
    }
}
