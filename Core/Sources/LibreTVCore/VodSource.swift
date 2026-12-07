import Foundation

/// An Apple CMS (苹果CMS) collection API, e.g. `https://example.com/api.php/provide/vod`.
public struct VodSource: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var url: String
    /// Optional detail-page root, for sources whose list API omits play URLs.
    public var detail: String?
    public var isAdult: Bool
    public var isEnabled: Bool

    public var id: String { url }

    public init(name: String, url: String, detail: String? = nil, isAdult: Bool = false, isEnabled: Bool = true) {
        self.name = name
        self.url = url
        self.detail = detail
        self.isAdult = isAdult
        self.isEnabled = isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? SourceURL.hostname(of: url)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        isAdult = try c.decodeIfPresent(Bool.self, forKey: .isAdult) ?? false
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

public enum SourceURL {
    /// Trims whitespace and empty `?`/`#` tails; returns nil unless it is an absolute http(s) URL.
    public static func normalize(_ raw: Any?, trimTrailingSlash: Bool = true) -> String? {
        guard let raw = raw as? String else { return nil }
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        while let last = value.last, last == "?" || last == "#" { value.removeLast() }
        if trimTrailingSlash {
            while value.hasSuffix("/") { value.removeLast() }
        }
        guard let url = URL(string: value), url.host != nil else { return nil }
        return value
    }

    public static func hostname(of url: String) -> String {
        URL(string: url)?.host ?? url
    }
}

public struct SourceListPayload: Sendable, Equatable {
    public var name: String?
    public var sources: [VodSource]
}

/// Parses the source-list formats LibreTV accepts: LibreTV-SourceList JSON
/// (`{ name, sources: [...] }` or a bare array) and TVBox configs (`{ sites: [...] }`).
public enum SourceListParser {
    public static let maxSources = 100

    private static let cmsAPIPattern = try! NSRegularExpression(
        pattern: #"/api\.php/provide/vod(?![^?#]*/at/xml)(?:[/?#]|$)"#,
        options: [.caseInsensitive]
    )

    public static func parse(_ data: Data) throws -> SourceListPayload {
        try parse(json: JSONLoose.parse(data))
    }

    public static func parse(json: Any) throws -> SourceListPayload {
        if let object = json as? [String: Any], object["sites"] is [Any] || object["lives"] is [Any] {
            return try parseTVBox(object)
        }
        let rawItems: [Any]
        var name: String?
        if let array = json as? [Any] {
            rawItems = array
        } else if let object = json as? [String: Any] {
            rawItems = object["sources"] as? [Any] ?? []
            name = nonEmpty(object["name"])
        } else {
            rawItems = []
        }
        var seen = Set<String>()
        var sources: [VodSource] = []
        for case let item as [String: Any] in rawItems {
            if sources.count >= maxSources { break }
            guard let url = SourceURL.normalize(item["url"]), seen.insert(url).inserted else { continue }
            sources.append(VodSource(
                name: nonEmpty(item["name"]) ?? SourceURL.hostname(of: url),
                url: url,
                detail: SourceURL.normalize(item["detail"]),
                isAdult: item["isAdult"] as? Bool ?? false
            ))
        }
        if sources.isEmpty {
            throw LibreTVError.invalidResponse("订阅内容中没有可用的点播源")
        }
        return SourceListPayload(name: name, sources: sources)
    }

    private static func parseTVBox(_ object: [String: Any]) throws -> SourceListPayload {
        var seen = Set<String>()
        var sources: [VodSource] = []
        for case let site as [String: Any] in object["sites"] as? [Any] ?? [] {
            if sources.count >= maxSources { break }
            guard let api = nonEmpty(site["api"]) else { continue }
            let type = intValue(site["type"])
            if type == 3 { continue }
            let matchesCMS = cmsAPIPattern.firstMatch(in: api, range: NSRange(api.startIndex..., in: api)) != nil
            let usable = type == 1 || ((type == nil || type == 0 || type == 4) && matchesCMS)
            guard usable, let url = SourceURL.normalize(api), seen.insert(url).inserted else { continue }
            sources.append(VodSource(name: nonEmpty(site["name"]) ?? SourceURL.hostname(of: url), url: url))
        }
        if sources.isEmpty {
            throw LibreTVError.invalidResponse("TVBox 配置中没有可直接使用的 CMS 接口")
        }
        return SourceListPayload(name: nil, sources: sources)
    }

    static func nonEmpty(_ raw: Any?) -> String? {
        guard let s = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    static func intValue(_ raw: Any?) -> Int? {
        if let n = raw as? Int { return n }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}
