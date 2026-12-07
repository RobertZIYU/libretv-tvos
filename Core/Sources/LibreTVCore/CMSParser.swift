import Foundation

public struct SearchHit: Codable, Hashable, Identifiable, Sendable {
    public var sourceName: String
    public var sourceURL: String
    public var vodId: String
    public var name: String
    public var pic: String?
    public var typeName: String?
    public var year: String?
    public var area: String?
    public var remarks: String?

    public var id: String { "\(sourceURL)|\(vodId)" }

    public init(
        sourceName: String, sourceURL: String, vodId: String, name: String,
        pic: String? = nil, typeName: String? = nil, year: String? = nil, area: String? = nil, remarks: String? = nil
    ) {
        self.sourceName = sourceName
        self.sourceURL = sourceURL
        self.vodId = vodId
        self.name = name
        self.pic = pic
        self.typeName = typeName
        self.year = year
        self.area = area
        self.remarks = remarks
    }
}

public struct Episode: Codable, Hashable, Sendable {
    public var name: String
    public var url: String

    public init(name: String, url: String) {
        self.name = name
        self.url = url
    }
}

public struct VideoDetail: Hashable, Sendable {
    public var title: String?
    public var cover: String?
    public var desc: String?
    public var typeName: String?
    public var year: String?
    public var area: String?
    public var director: String?
    public var actor: String?
    public var remarks: String?
    public var episodes: [Episode]
}

/// Apple CMS response parsing, ported from LibreTV's `cms-parser.ts`.
public enum CMSParser {
    public static func parseSearchList(_ json: Any, source: VodSource) throws -> (hits: [SearchHit], pageCount: Int) {
        guard let object = json as? [String: Any] else {
            throw LibreTVError.invalidResponse("API返回的数据格式无效")
        }
        // Some sources return `list: null` for no results.
        let list: [Any]
        switch object["list"] {
        case nil, is NSNull: list = []
        case let array as [Any]: list = array
        default: throw LibreTVError.invalidResponse("API返回的数据格式无效")
        }
        let hits = list.compactMap { raw -> SearchHit? in
            guard let vod = raw as? [String: Any] else { return nil }
            let id = string(vod["vod_id"]) ?? ""
            let name = string(vod["vod_name"]) ?? ""
            guard !id.isEmpty, !name.isEmpty else { return nil }
            return SearchHit(
                sourceName: source.name,
                sourceURL: source.url,
                vodId: id,
                name: name,
                pic: string(vod["vod_pic"]),
                typeName: string(vod["type_name"]),
                year: string(vod["vod_year"]),
                area: string(vod["vod_area"]),
                remarks: string(vod["vod_remarks"])
            )
        }
        let pageCount = max(1, Int(string(object["pagecount"]) ?? "1") ?? 1)
        return (hits, pageCount)
    }

    public static func parseDetail(_ json: Any) throws -> VideoDetail {
        guard let object = json as? [String: Any],
              let list = object["list"] as? [[String: Any]],
              let vod = list.first else {
            throw LibreTVError.invalidResponse("获取到的详情内容无效")
        }
        var episodes = extractEpisodes(playURL: string(vod["vod_play_url"]) ?? "")
        if episodes.isEmpty {
            episodes = extractM3U8(fromText: string(vod["vod_content"]) ?? "")
        }
        return VideoDetail(
            title: string(vod["vod_name"]),
            cover: string(vod["vod_pic"]),
            desc: string(vod["vod_content"]).map(plainText),
            typeName: string(vod["type_name"]),
            year: string(vod["vod_year"]),
            area: string(vod["vod_area"]),
            director: string(vod["vod_director"]),
            actor: string(vod["vod_actor"]),
            remarks: string(vod["vod_remarks"]),
            episodes: episodes
        )
    }

    /// `vod_play_url` is `line1$$$line2`, each line `ep1$url1#ep2$url2`. Some sources put a web share page
    /// first and the real m3u8 in a later line, so the first line containing an m3u8 wins.
    public static func extractEpisodes(playURL: String) -> [Episode] {
        guard !playURL.isEmpty else { return [] }
        let lines = playURL.components(separatedBy: "$$$").map { line -> [Episode] in
            let entries = line.components(separatedBy: "#").filter { !$0.isEmpty }
            return entries.enumerated().compactMap { index, entry in
                let parts = entry.components(separatedBy: "$")
                let url = (parts.count > 1 ? parts[1] : parts[0]).trimmingCharacters(in: .whitespaces)
                guard url.hasPrefix("http://") || url.hasPrefix("https://") else { return nil }
                let name = parts.count > 1 ? parts[0].trimmingCharacters(in: .whitespaces) : ""
                return Episode(name: name.isEmpty ? "第\(index + 1)集" : name, url: url)
            }
        }.filter { !$0.isEmpty }
        return lines.first { line in line.contains { $0.url.contains(".m3u8") } } ?? lines.first ?? []
    }

    public static func extractM3U8(fromText text: String) -> [Episode] {
        matches(#"\$(https?://[^"'\s]+?\.m3u8)"#, in: text)
            .enumerated()
            .map { Episode(name: "第\($0.offset + 1)集", url: $0.element) }
    }

    /// For sources whose list API lacks play URLs: scrape the detail page HTML.
    public static func parseDetailPageHTML(_ html: String) -> [Episode] {
        var links = matches(#"\$(https?://[^"'\s]+?\.m3u8)"#, in: html)
        if links.isEmpty {
            links = matches(#"\$(https?://[^"'\s]+?/\d{8}/\d+_[a-f0-9]+/index\.m3u8)"#, in: html)
        }
        var seen = Set<String>()
        return links
            .map { link in link.firstIndex(of: "(").map { String(link[..<$0]) } ?? link }
            .filter { seen.insert($0).inserted }
            .enumerated()
            .map { Episode(name: "第\($0.offset + 1)集", url: $0.element) }
    }

    private static let adultKeywords = [
        "伦理片", "福利", "倫理片", "福利片", "日本伦理", "日本福利", "日本福利片", "日本伦理片", "擦边短剧", "擦边", "韩国伦理",
        "里番动漫", "门事件", "萝莉少女", "制服诱惑", "国产传媒", "cosplay", "黑丝诱惑", "无码", "日本无码", "有码", "日本有码",
        "SWAG", "网红主播", "色情片", "同性片", "福利视频", "无码高清", "有码高清", "91视频", "自拍偷拍", "mini传媒",
    ]

    public static func isAdultContent(_ typeName: String?) -> Bool {
        guard let typeName, !typeName.isEmpty else { return false }
        return adultKeywords.contains { typeName.contains($0) }
    }

    static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&ldquo;": "“", "&rdquo;": "”", "&hellip;": "…", "&mdash;": "—"]
        for (entity, value) in entities {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func string(_ raw: Any?) -> String? {
        let value: String?
        switch raw {
        case let s as String: value = s
        case let n as NSNumber: value = n.stringValue
        default: value = nil
        }
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}
