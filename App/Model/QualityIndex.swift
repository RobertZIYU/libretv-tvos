import Foundation
import LibreTVCore
import Observation

/// What resolution the user's sources have a Douban title in, found by searching a few sources and probing the
/// matching streams (sources don't label quality). Results are remembered so the 高清 category fills instantly later.
@MainActor
@Observable
final class QualityIndex {
    struct Entry: Codable {
        /// Best vertical resolution found; 0 when no source had it playable.
        var height: Int
        var checkedAt: Date
    }

    /// How well each source has served these checks, so later titles ask the sources that work from here first.
    struct SourceScores: Codable {
        var scores: [String: Double] = [:]
        var since = Date()
    }

    private(set) var entries: [String: Entry]
    private var sourceScores: SourceScores
    private var inFlight: [String: Task<(height: Int, trusted: Bool), Never>] = [:]
    private var unsaved = 0

    private static let defaultsKey = "qualityIndex.v1"
    private static let scoresKey = "qualityIndex.sources.v1"
    /// Sources searched per title, taken from the top of the user's list; more finds more but costs requests.
    private static let sourcesPerTitle = 6
    private static let probesPerTitle = 3

    init() {
        let data = UserDefaults.standard.data(forKey: Self.defaultsKey)
        entries = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let scores = UserDefaults.standard.data(forKey: Self.scoresKey).flatMap { try? JSONDecoder().decode(SourceScores.self, from: $0) }
        // A week on, blocked sources may work again (or the user is on another network): start afresh.
        sourceScores = scores.flatMap { Date().timeIntervalSince($0.since) < 7 * 86_400 ? $0 : nil } ?? SourceScores()
    }

    /// Best-scoring sources first; untried ones (score 0) come before ones that keep failing, list order breaks ties.
    private func ranked(_ sources: [VodSource]) -> [VodSource] {
        sources.enumerated()
            .sorted { lhs, rhs in
                let (a, b) = (sourceScores.scores[lhs.element.url] ?? 0, sourceScores.scores[rhs.element.url] ?? 0)
                return a != b ? a > b : lhs.offset < rhs.offset
            }
            .prefix(Self.sourcesPerTitle)
            .map(\.element)
    }

    static func key(_ item: DoubanItem) -> String { "\(TitleMatching.normalize(item.title))|\(item.year ?? "")" }

    /// A remembered result still worth trusting: finds last a week, misses two days (sources add titles often).
    func knownHeight(_ item: DoubanItem) -> Int? {
        guard let entry = entries[Self.key(item)] else { return nil }
        let age = Date().timeIntervalSince(entry.checkedAt)
        return age < (entry.height > 0 ? 7 : 2) * 86_400 ? entry.height : nil
    }

    func height(of item: DoubanItem, sources: [VodSource]) async -> Int {
        if let known = knownHeight(item) { return known }
        let key = Self.key(item)
        if let running = inFlight[key] { return await running.value.height }
        let picked = ranked(sources)
        let task = Task { () -> (height: Int, trusted: Bool) in
            let (height, outcomes) = await Self.measure(title: item.title, year: item.year, sources: picked)
            for (url, delta) in outcomes {
                sourceScores.scores[url] = min(30, max(-5, (sourceScores.scores[url] ?? 0) + delta))
            }
            // A miss while some source failed may just mean the wrong sources were asked: don't remember it.
            return (height: height, trusted: height > 0 || !outcomes.values.contains(-1))
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if result.trusted {
            entries[key] = Entry(height: result.height, checkedAt: Date())
            unsaved += 1
            if unsaved >= 10 { save() }
        }
        return result.height
    }

    func save() {
        unsaved = 0
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        entries = entries.filter { $0.value.checkedAt > cutoff }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
        if let data = try? JSONEncoder().encode(sourceScores) { UserDefaults.standard.set(data, forKey: Self.scoresKey) }
    }

    /// Searches every picked source at once, then probes the first few matches; stops at the first 1080P one.
    /// Also returns a score change per source: failing costs, a playable stream earns, a 1080P one earns more.
    private nonisolated static func measure(title: String, year: String?, sources: [VodSource]) async -> (Int, [String: Double]) {
        let cms = CMSClient(maxPages: 1, sourceTimeout: 8)
        var outcomes: [String: Double] = [:]
        let found = await withTaskGroup(of: (Int, [SearchHit]?).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask { (index, try? await cms.search(title, in: source)) }
            }
            var results: [(Int, [SearchHit]?)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }
        }
        var candidates: [(SearchHit, VodSource)] = []
        for (index, hits) in found {
            let source = sources[index]
            guard let hits else {
                outcomes[source.url] = -1
                continue
            }
            if let hit = QualityMatching.hits(hits, matching: title, year: year).first {
                candidates.append((hit, source))
            } else {
                outcomes[source.url] = -0.25
            }
        }
        let best = await withTaskGroup(of: (String, Int?).self) { group in
            for (hit, source) in candidates.prefix(probesPerTitle) {
                group.addTask {
                    let result = await cms.probe(hit, source: source, timeout: 8)
                    return (source.url, result.isPlayable ? result.height ?? 0 : nil)
                }
            }
            var best = 0
            for await (url, height) in group {
                outcomes[url] = height.map { QualityMatching.isHighDefinition($0) ? 2 : 1 } ?? -1
                best = max(best, height ?? 0)
                if QualityMatching.isHighDefinition(best) {
                    group.cancelAll()
                    break
                }
            }
            return best
        }
        return (best, outcomes)
    }
}
