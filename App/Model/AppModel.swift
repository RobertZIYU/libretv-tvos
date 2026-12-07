import Foundation
import LibreTVCore
import Observation

struct WatchRecord: Codable, Hashable, Identifiable {
    var hit: SearchHit
    var episodeIndex: Int
    var episodeName: String
    var position: Double
    var duration: Double
    var updatedAt: Date

    var id: String { hit.id }
    /// One history entry per title, whichever source it was last watched from.
    var titleKey: String { TitleMatching.normalize(hit.name) }

    var progress: Double {
        duration > 0 ? min(1, position / duration) : 0
    }
}

struct AppSettings: Codable, Equatable {
    var filterAdult = true
    var filterAds = true
    var autoplayNext = true
    var serverURL = ""
}

/// App-wide state, persisted in UserDefaults (tvOS has no durable Documents directory).
@MainActor
@Observable
final class AppModel {
    var sources: [VodSource] { didSet { save(sources, key: Keys.sources) } }
    var settings: AppSettings { didSet { save(settings, key: Keys.settings) } }
    private(set) var history: [WatchRecord] { didSet { save(history, key: Keys.history) } }
    private(set) var favorites: [SearchHit] { didSet { save(favorites, key: Keys.favorites) } }
    private(set) var searchHistory: [String] { didSet { save(searchHistory, key: Keys.searchHistory) } }
    private(set) var health: [String: SourceHealth] { didSet { save(health, key: Keys.health) } }

    /// The episode currently presented full-screen; not persisted.
    var nowPlaying: PlaybackRequest?

    let cms = CMSClient()
    let douban = DoubanClient()
    let importer = LibreTVServerImporter()

    private enum Keys {
        static let sources = "sources.v1"
        static let settings = "settings.v1"
        static let history = "history.v1"
        static let favorites = "favorites.v1"
        static let searchHistory = "searchHistory.v1"
        static let bundledSeen = "bundledSourcesSeen.v1"
        static let health = "sourceHealth.v1"
    }

    private static let maxHistory = 100
    private static let maxSearchHistory = 20

    init() {
        let defaults = UserDefaults.standard
        sources = Self.load([VodSource].self, key: Keys.sources, defaults: defaults) ?? Self.bundledSources()
        settings = Self.load(AppSettings.self, key: Keys.settings, defaults: defaults) ?? AppSettings()
        history = Self.oneEntryPerTitle(Self.load([WatchRecord].self, key: Keys.history, defaults: defaults) ?? [])
        favorites = Self.load([SearchHit].self, key: Keys.favorites, defaults: defaults) ?? []
        searchHistory = Self.load([String].self, key: Keys.searchHistory, defaults: defaults) ?? []
        health = Self.load([String: SourceHealth].self, key: Keys.health, defaults: defaults) ?? [:]
        mergeNewBundledSources()
    }

    /// Adds sources newly added to Sources.json since the last launch, without resurrecting ones the user deleted.
    private func mergeNewBundledSources() {
        let defaults = UserDefaults.standard
        let bundled = Self.bundledSources()
        let seen = Set(defaults.stringArray(forKey: Keys.bundledSeen) ?? sources.map(\.url))
        addSources(bundled.filter { !seen.contains($0.url) })
        defaults.set(Array(seen.union(bundled.map(\.url))), forKey: Keys.bundledSeen)
    }

    var enabledSources: [VodSource] {
        sources.filter { $0.isEnabled && (!settings.filterAdult || !$0.isAdult) }
    }

    /// Enabled sources minus the ones paused after repeated search failures.
    var searchableSources: [VodSource] {
        enabledSources.filter { !(health[$0.url]?.isPaused() ?? false) }
    }

    var pausedSources: [VodSource] {
        enabledSources.filter { health[$0.url]?.isPaused() ?? false }
    }

    /// Searches every searchable source (or every enabled one with `includePaused`), recording each source's outcome.
    func searchAll(_ query: String, includePaused: Bool = false) -> AsyncStream<SourceSearchOutcome> {
        let upstream = cms.searchAll(query, sources: includePaused ? enabledSources : searchableSources, filterAdult: settings.filterAdult)
        return AsyncStream { continuation in
            let task = Task { @MainActor in
                for await outcome in upstream {
                    guard !Task.isCancelled else { break }
                    self.health[outcome.source.url, default: SourceHealth()].recordSearch(succeeded: outcome.error == nil)
                    continuation.yield(outcome)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func resume(_ source: VodSource) {
        health[source.url]?.resume()
    }

    func resumeAllSources() {
        for url in health.keys { health[url]?.resume() }
    }

    func source(for hit: SearchHit) -> VodSource {
        sources.first { $0.url == hit.sourceURL } ?? VodSource(name: hit.sourceName, url: hit.sourceURL)
    }

    // MARK: Sources

    /// Adds sources not already present (matched by URL); returns how many were new.
    @discardableResult
    func addSources(_ incoming: [VodSource]) -> Int {
        let existing = Set(sources.map(\.url))
        let fresh = incoming.filter { !existing.contains($0.url) }
        sources.append(contentsOf: fresh)
        return fresh.count
    }

    func removeSource(_ source: VodSource) {
        sources.removeAll { $0.url == source.url }
    }

    func toggleSource(_ source: VodSource) {
        guard let index = sources.firstIndex(where: { $0.url == source.url }) else { return }
        sources[index].isEnabled.toggle()
    }

    func resetToBundledSources() {
        sources = Self.bundledSources()
    }

    /// `Sources.json` in the app bundle uses the LibreTV-SourceList format; edit it before building to preload sources.
    static func bundledSources() -> [VodSource] {
        guard let url = Bundle.main.url(forResource: "Sources", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let payload = try? SourceListParser.parse(data) else { return [] }
        return payload.sources
    }

    // MARK: History & favorites

    func record(_ hit: SearchHit, episodeIndex: Int, episodeName: String, position: Double, duration: Double) {
        let titleKey = TitleMatching.normalize(hit.name)
        var list = history.filter { $0.id != hit.id && $0.titleKey != titleKey }
        list.insert(WatchRecord(
            hit: hit, episodeIndex: episodeIndex, episodeName: episodeName,
            position: position, duration: duration, updatedAt: Date()
        ), at: 0)
        history = Array(list.prefix(Self.maxHistory))
    }

    func watchRecord(for hit: SearchHit) -> WatchRecord? {
        history.first { $0.id == hit.id }
    }

    func watchRecord(forAnyOf hits: [SearchHit]) -> WatchRecord? {
        let ids = Set(hits.map(\.id))
        let titles = Set(hits.map { TitleMatching.normalize($0.name) })
        return history.first { ids.contains($0.id) } ?? history.first { titles.contains($0.titleKey) }
    }

    /// Keeps the newest entry of each title (history is newest first).
    private static func oneEntryPerTitle(_ records: [WatchRecord]) -> [WatchRecord] {
        var seen: Set<String> = []
        return records.filter { seen.insert($0.titleKey).inserted }
    }

    func removeHistory(_ record: WatchRecord) {
        history.removeAll { $0.id == record.id }
    }

    func clearHistory() {
        history = []
    }

    func isFavorite(_ hit: SearchHit) -> Bool {
        favorites.contains { $0.id == hit.id }
    }

    func toggleFavorite(_ hit: SearchHit) {
        if isFavorite(hit) {
            favorites.removeAll { $0.id == hit.id }
        } else {
            favorites.insert(hit, at: 0)
        }
    }

    func rememberSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchHistory = Array(([trimmed] + searchHistory.filter { $0 != trimmed }).prefix(Self.maxSearchHistory))
    }

    func clearSearchHistory() {
        searchHistory = []
    }

    // MARK: Persistence

    private func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String, defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
