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

/// A favorite title. `hit` is the source it was saved from; favorites synced from the desktop may not have one.
struct FavoriteItem: Codable, Hashable, Identifiable {
    var title: String
    var year: String?
    var pic: String?
    var typeName: String?
    var hit: SearchHit?
    var updatedAt: Date

    var id: String { titleKey }
    var titleKey: String { TitleMatching.normalize(title) }

    init(hit: SearchHit, updatedAt: Date = Date()) {
        self.init(title: hit.name, year: hit.year, pic: hit.pic, typeName: hit.typeName, hit: hit, updatedAt: updatedAt)
    }

    init(title: String, year: String?, pic: String?, typeName: String?, hit: SearchHit?, updatedAt: Date) {
        self.title = title
        self.year = year
        self.pic = pic
        self.typeName = typeName
        self.hit = hit
        self.updatedAt = updatedAt
    }
}

/// When each title was removed from history or favorites, so a sync doesn't bring it back.
struct SyncTombstones: Codable, Equatable {
    var history: [String: Date] = [:]
    var favorites: [String: Date] = [:]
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
    private(set) var history: [WatchRecord] { didSet { save(history, key: profileKey(Keys.history)); localDataChanged() } }
    private(set) var favorites: [FavoriteItem] { didSet { save(favorites, key: profileKey(Keys.favorites)); localDataChanged() } }
    private(set) var tombstones: SyncTombstones { didSet { save(tombstones, key: profileKey(Keys.tombstones)) } }
    private(set) var searchHistory: [String] { didSet { save(searchHistory, key: profileKey(Keys.searchHistory)) } }
    /// The signed-in account whose history and favorites are loaded; nil is the guest (not signed in).
    private(set) var profile: String?
    private(set) var health: [String: SourceHealth] { didSet { save(health, key: Keys.health) } }

    /// The episode currently presented full-screen; not persisted.
    var nowPlaying: PlaybackRequest?

    let cms = CMSClient()
    let douban = DoubanClient()
    let quality = QualityIndex()
    let importer = LibreTVServerImporter()
    let sync: SyncService
    /// Set while merging a sync result, so applying it doesn't schedule another sync.
    private var isApplyingSync = false

    private enum Keys {
        static let sources = "sources.v1"
        static let settings = "settings.v1"
        static let history = "history.v1"
        static let legacyFavorites = "favorites.v1"
        static let favorites = "favorites.v2"
        static let tombstones = "syncTombstones.v1"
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
        let sync = SyncService()
        self.sync = sync
        let data = Self.loadProfileData(sync.session?.username)
        profile = sync.session?.username
        history = data.history
        favorites = data.favorites
        tombstones = data.tombstones
        searchHistory = data.searchHistory
        health = Self.load([String: SourceHealth].self, key: Keys.health, defaults: defaults) ?? [:]
        mergeNewBundledSources()
        sync.app = self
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
        tombstones.history[record.titleKey] = Date()
        history.removeAll { $0.titleKey == record.titleKey }
    }

    func clearHistory() {
        let now = Date()
        for record in history { tombstones.history[record.titleKey] = now }
        history = []
    }

    func isFavorite(_ hit: SearchHit) -> Bool {
        let key = TitleMatching.normalize(hit.name)
        return favorites.contains { $0.titleKey == key }
    }

    func toggleFavorite(_ hit: SearchHit) {
        if isFavorite(hit) {
            removeFavorite(TitleMatching.normalize(hit.name))
        } else {
            favorites.insert(FavoriteItem(hit: hit), at: 0)
        }
    }

    func removeFavorite(_ titleKey: String) {
        tombstones.favorites[titleKey] = Date()
        favorites.removeAll { $0.titleKey == titleKey }
    }

    func rememberSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchHistory = Array(([trimmed] + searchHistory.filter { $0 != trimmed }).prefix(Self.maxSearchHistory))
    }

    func clearSearchHistory() {
        searchHistory = []
    }

    // MARK: Profiles

    private static let profileKeys = [Keys.history, Keys.favorites, Keys.legacyFavorites, Keys.tombstones, Keys.searchHistory]

    private static func key(_ base: String, profile: String?) -> String {
        profile.map { "\(base).\($0)" } ?? base
    }

    private func profileKey(_ base: String) -> String { Self.key(base, profile: profile) }

    private static func loadProfileData(_ profile: String?) -> (history: [WatchRecord], favorites: [FavoriteItem], tombstones: SyncTombstones, searchHistory: [String]) {
        let defaults = UserDefaults.standard
        let k = { key($0, profile: profile) }
        let favorites = load([FavoriteItem].self, key: k(Keys.favorites), defaults: defaults)
            ?? (load([SearchHit].self, key: k(Keys.legacyFavorites), defaults: defaults) ?? []).map { FavoriteItem(hit: $0) }
        return (
            oneEntryPerTitle(load([WatchRecord].self, key: k(Keys.history), defaults: defaults) ?? []),
            favorites,
            load(SyncTombstones.self, key: k(Keys.tombstones), defaults: defaults) ?? SyncTombstones(),
            load([String].self, key: k(Keys.searchHistory), defaults: defaults) ?? []
        )
    }

    /// Copies one profile's saved history and favorites to another (e.g. the guest's to the first account signed in).
    static func copyProfileData(from source: String?, to target: String) {
        let defaults = UserDefaults.standard
        for base in profileKeys {
            if let value = defaults.object(forKey: key(base, profile: source)) {
                defaults.set(value, forKey: key(base, profile: target))
            }
        }
    }

    static func deleteProfileData(_ profile: String) {
        for base in profileKeys { UserDefaults.standard.removeObject(forKey: key(base, profile: profile)) }
    }

    /// Loads another account's (or the guest's) history and favorites in place of the current ones.
    func switchProfile(to newProfile: String?, copyingCurrent: Bool) {
        if copyingCurrent, let newProfile, newProfile != profile { Self.copyProfileData(from: profile, to: newProfile) }
        isApplyingSync = true
        defer { isApplyingSync = false }
        nowPlaying = nil
        profile = newProfile
        let data = Self.loadProfileData(newProfile)
        history = data.history
        favorites = data.favorites
        tombstones = data.tombstones
        searchHistory = data.searchHistory
    }

    // MARK: Sync

    private func localDataChanged() {
        if !isApplyingSync { sync.localDataChanged() }
    }

    /// Everything to send to the sync server: live entries plus recent removals.
    func syncDocument() -> SyncDocument {
        let ms = SyncEntry.milliseconds
        var doc = SyncDocument()
        for record in history {
            let hit = record.hit
            doc.history[record.titleKey] = SyncEntry(
                title: hit.name, year: hit.year, pic: hit.pic, typeName: hit.typeName,
                sourceName: hit.sourceName, sourceURL: hit.sourceURL, vodId: hit.vodId,
                episodeIndex: record.episodeIndex, episodeName: record.episodeName,
                position: record.position, duration: record.duration, updatedAt: ms(record.updatedAt)
            )
        }
        for item in favorites {
            doc.favorites[item.titleKey] = SyncEntry(
                title: item.title, year: item.year, pic: item.pic, typeName: item.typeName,
                sourceName: item.hit?.sourceName, sourceURL: item.hit?.sourceURL, vodId: item.hit?.vodId,
                updatedAt: ms(item.updatedAt)
            )
        }
        let cutoff = Date().addingTimeInterval(-90 * 24 * 3600)
        for (key, date) in tombstones.history where date > cutoff && doc.history[key] == nil {
            doc.history[key] = SyncEntry(updatedAt: ms(date), deleted: true)
        }
        for (key, date) in tombstones.favorites where date > cutoff && doc.favorites[key] == nil {
            doc.favorites[key] = SyncEntry(updatedAt: ms(date), deleted: true)
        }
        return doc
    }

    /// Merges the server's document into local state: per title, the newer change wins.
    func apply(_ doc: SyncDocument) {
        isApplyingSync = true
        defer { isApplyingSync = false }
        let ms = SyncEntry.milliseconds
        var nextTombstones = tombstones

        var records = Dictionary(history.map { ($0.titleKey, $0) }, uniquingKeysWith: { first, _ in first })
        for (key, entry) in doc.history {
            if let local = records[key], ms(local.updatedAt) >= entry.updatedAt { continue }
            if let removed = nextTombstones.history[key], ms(removed) >= entry.updatedAt { continue }
            if entry.isDeleted {
                records[key] = nil
                nextTombstones.history[key] = entry.date
            } else if let hit = syncedHit(entry) {
                records[key] = WatchRecord(
                    hit: hit, episodeIndex: entry.episodeIndex ?? 0, episodeName: entry.episodeName ?? "",
                    position: entry.position ?? 0, duration: entry.duration ?? 0, updatedAt: entry.date
                )
            }
        }

        var items = Dictionary(favorites.map { ($0.titleKey, $0) }, uniquingKeysWith: { first, _ in first })
        for (key, entry) in doc.favorites {
            if let local = items[key], ms(local.updatedAt) >= entry.updatedAt { continue }
            if let removed = nextTombstones.favorites[key], ms(removed) >= entry.updatedAt { continue }
            if entry.isDeleted {
                items[key] = nil
                nextTombstones.favorites[key] = entry.date
            } else if let title = entry.title {
                items[key] = FavoriteItem(
                    title: title, year: entry.year, pic: entry.pic, typeName: entry.typeName,
                    hit: entry.vodId == nil ? nil : syncedHit(entry), updatedAt: entry.date
                )
            }
        }

        let newHistory = Array(records.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(Self.maxHistory))
        let newFavorites = items.values.sorted { $0.updatedAt > $1.updatedAt }
        if newHistory != history { history = newHistory }
        if newFavorites != favorites { favorites = newFavorites }
        if nextTombstones != tombstones { tombstones = nextTombstones }
    }

    /// Rebuilds a source hit from a synced entry, matching the source by URL, then by name.
    private func syncedHit(_ entry: SyncEntry) -> SearchHit? {
        guard let title = entry.title else { return nil }
        let source = sources.first { $0.url == entry.sourceURL } ?? sources.first { $0.name == entry.sourceName }
        return SearchHit(
            sourceName: source?.name ?? entry.sourceName ?? "", sourceURL: source?.url ?? entry.sourceURL ?? "",
            vodId: entry.vodId ?? "", name: title, pic: entry.pic, typeName: entry.typeName, year: entry.year
        )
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
