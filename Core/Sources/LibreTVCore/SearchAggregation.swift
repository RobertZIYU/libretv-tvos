import Foundation

/// One title merged across sources, like LibreTV's 跨源同名聚合 card.
public struct SearchGroup: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var year: String?
    public var typeName: String?
    public var pic: String?
    public var hits: [SearchHit]

    public var remarks: String? { hits.lazy.compactMap(\.remarks).first }
}

public enum SearchAggregation {
    /// Groups hits by normalized title (and year when known). Exact title matches sort first,
    /// then titles found on more sources.
    public static func group(_ hits: [SearchHit], query: String) -> [SearchGroup] {
        var order: [String] = []
        var groups: [String: SearchGroup] = [:]
        var seenHits = Set<String>()

        for hit in hits where seenHits.insert(hit.id).inserted {
            let normalized = TitleMatching.normalize(hit.name)
            let year = validYear(hit.year)
            let key = year.map { "\(normalized)|\($0)" } ?? normalized
            if groups[key] == nil {
                order.append(key)
                groups[key] = SearchGroup(id: key, title: hit.name, year: year, typeName: hit.typeName, pic: hit.pic, hits: [])
            }
            groups[key]?.hits.append(hit)
            if groups[key]?.pic == nil { groups[key]?.pic = hit.pic }
            if groups[key]?.typeName == nil { groups[key]?.typeName = hit.typeName }
        }

        // A yearless group folds into the only same-title group that has a year.
        for key in order where groups[key]?.year == nil {
            guard let yearless = groups[key] else { continue }
            let siblings = order.filter { $0.hasPrefix("\(key)|") && groups[$0] != nil }
            guard siblings.count == 1, let target = siblings.first else { continue }
            groups[target]?.hits.append(contentsOf: yearless.hits)
            if groups[target]?.pic == nil { groups[target]?.pic = yearless.pic }
            groups[key] = nil
        }

        let exact = TitleMatching.normalize(query)
        return order.compactMap { groups[$0] }.enumerated().sorted { lhs, rhs in
            let lExact = TitleMatching.normalize(lhs.element.title) == exact
            let rExact = TitleMatching.normalize(rhs.element.title) == exact
            if lExact != rExact { return lExact }
            if lhs.element.hits.count != rhs.element.hits.count { return lhs.element.hits.count > rhs.element.hits.count }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static let seriesJunk = ["解说", "预告", "花絮", "片段", "彩蛋", "速看", "精编", "抢先看"]

    /// Other seasons of the same series as `currentTitle`, ordered by season. Spin-offs and clips are excluded.
    public static func seriesEntries(_ groups: [SearchGroup], currentTitle: String) -> [SearchGroup] {
        let base = TitleMatching.normalize(TitleMatching.seriesBase(currentTitle))
        let current = TitleMatching.normalize(currentTitle)
        guard !base.isEmpty else { return [] }
        let entries = groups.compactMap { group -> (season: Int, group: SearchGroup)? in
            let normalized = TitleMatching.normalize(group.title)
            guard normalized != current, !seriesJunk.contains(where: group.title.contains) else { return nil }
            if normalized == base { return (1, group) }
            if let season = TitleMatching.seasonInfo(group.title), TitleMatching.normalize(season.base) == base {
                return (season.number, group)
            }
            if let sequel = TitleMatching.sequelInfo(group.title), TitleMatching.normalize(sequel.base) == base {
                return (sequel.number, group)
            }
            return nil
        }
        return entries.sorted {
            if $0.season != $1.season { return $0.season < $1.season }
            return ($0.group.year ?? "") < ($1.group.year ?? "")
        }.map(\.group)
    }

    static func validYear(_ raw: String?) -> String? {
        guard let raw, raw.count == 4, let value = Int(raw), (1900...2100).contains(value) else { return nil }
        return raw
    }
}
