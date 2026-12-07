#if os(iOS)
import Foundation
import LibreTVCore
import Observation
import UIKit

/// One downloaded (or downloading) episode. Files live in `DownloadStore.directory/<id>/`.
struct DownloadItem: Codable, Identifiable, Hashable {
    enum State: Codable, Hashable {
        case queued, downloading, done
        case failed(String)
    }

    var id: String
    var hit: SearchHit
    var title: String
    var pic: String?
    /// The title's full episode list when downloaded, so offline playback keeps real episode numbers.
    var episodes: [Episode]
    var episodeIndex: Int
    var state: State
    /// The playable file: index.m3u8 for HLS, video.mp4 for a direct file.
    var entryFile: String
    var fileCount: Int
    var doneCount: Int
    var bytes: Int64
    var createdAt: Date
    /// Sampled before downloading; replaced by a projection from real files once a few have arrived.
    var estimatedBytes: Int64?

    /// Best guess at the finished size.
    var expectedBytes: Int64? {
        if isDone { return bytes }
        if doneCount >= 8, fileCount > 0 { return bytes * Int64(fileCount) / Int64(doneCount) }
        return estimatedBytes
    }

    var episodeName: String { episodes.indices.contains(episodeIndex) ? episodes[episodeIndex].name : "" }
    var progress: Double { fileCount > 0 ? Double(doneCount) / Double(fileCount) : 0 }
    var isDone: Bool { state == .done }
}

/// Downloads episodes for offline viewing with a background URLSession, so they continue while the phone is
/// locked. Ads are stripped from the playlist first; one episode downloads at a time, the rest wait in order.
@MainActor
@Observable
final class DownloadStore {
    static let shared = DownloadStore()
    nonisolated static let sessionIdentifier = "LibreTV.downloads"
    nonisolated static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var url = base.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()

    private(set) var items: [DownloadItem] = []
    /// Estimated size per episode URL, so the picker doesn't measure the same episode twice.
    private(set) var estimates: [String: Int64] = [:]
    /// Set by the app delegate when iOS wakes the app to finish background downloads.
    var backgroundCompletion: (() -> Void)?

    private let delegate = DownloadSessionDelegate()
    private var session: URLSession!
    private var pending: [String: Int] = [:]
    private var failed: [String: Int] = [:]
    private var rounds: [String: Int] = [:]
    private static let maxRounds = 4
    private static let indexFile = directory.appendingPathComponent("index.json")

    private init() {
        items = (try? JSONDecoder().decode([DownloadItem].self, from: Data(contentsOf: Self.indexFile))) ?? []
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 30
        config.httpAdditionalHeaders = ["User-Agent": HTTPClient.browserUserAgent]
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        delegate.store = self
        Task { await reconcile() }
    }

    // MARK: Queries

    func item(for hit: SearchHit, episode index: Int) -> DownloadItem? {
        items.first { $0.hit.id == hit.id && $0.episodeIndex == index }
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    // MARK: Adding

    /// Prepares each episode (fetches and ad-filters its playlist) and queues it. Returns failures by episode name.
    @discardableResult
    func download(hit: SearchHit, title: String, pic: String?, episodes: [Episode], indices: [Int], filterAds: Bool) async -> [String] {
        var problems: [String] = []
        for index in indices where episodes.indices.contains(index) && item(for: hit, episode: index) == nil {
            let id = UUID().uuidString
            let folder = Self.directory.appendingPathComponent(id, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let (entry, resources) = try await Self.prepare(episodes[index].url, into: folder, filterAds: filterAds)
                var estimate = estimates[episodes[index].url]
                if estimate == nil { estimate = await Self.sampleSize(resources) }
                items.append(DownloadItem(
                    id: id, hit: hit, title: title, pic: pic, episodes: episodes, episodeIndex: index, state: .queued,
                    entryFile: entry, fileCount: resources.count, doneCount: 0, bytes: 0, createdAt: Date(), estimatedBytes: estimate
                ))
            } catch {
                try? FileManager.default.removeItem(at: folder)
                problems.append("\(episodes[index].name)：\(error.localizedDescription)")
            }
        }
        save()
        pump()
        return problems
    }

    /// Roughly how big an episode will be, measured the same way it would be downloaded (ads stripped).
    func estimateSize(of urlString: String, filterAds: Bool) async -> Int64? {
        if let known = estimates[urlString] { return known }
        guard let resources = try? await Self.resources(for: urlString, filterAds: filterAds),
              let size = await Self.sampleSize(resources) else { return nil }
        estimates[urlString] = size
        return size
    }

    /// Segment count × the average size of a few segments spread through the episode.
    private static func sampleSize(_ resources: [HLSDownloadPlan.Resource]) async -> Int64? {
        let media = resources.filter { $0.file.hasPrefix("s") || $0.file == "video.mp4" }
        guard !media.isEmpty else { return nil }
        let picks = Set((1...5).map { media.count * $0 / 6 }).filter { media.indices.contains($0) }
        var sizes: [Int64] = []
        await withTaskGroup(of: Int64?.self) { group in
            for index in picks {
                group.addTask { await remoteSize(media[index].url) }
            }
            for await size in group { if let size { sizes.append(size) } }
        }
        guard !sizes.isEmpty else { return nil }
        return sizes.reduce(0, +) / Int64(sizes.count) * Int64(media.count)
    }

    /// Asks for one byte and reads the total from Content-Range, so nothing big is downloaded.
    private static func remoteSize(_ urlString: String) async -> Int64? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(HTTPClient.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (data, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 206, let range = http.value(forHTTPHeaderField: "Content-Range"),
           let total = range.split(separator: "/").last.flatMap({ Int64($0) }) {
            return total
        }
        return (200..<300).contains(http.statusCode) && !data.isEmpty ? Int64(data.count) : nil
    }

    /// Writes the local playlist and the list of files to fetch; returns the entry file and those resources.
    private static func prepare(_ urlString: String, into folder: URL, filterAds: Bool) async throws -> (String, [HLSDownloadPlan.Resource]) {
        let (plan, resources) = try await downloadPlan(for: urlString, filterAds: filterAds)
        if let plan {
            try Data(plan.playlist.utf8).write(to: folder.appendingPathComponent("index.m3u8"))
        }
        try JSONEncoder().encode(resources).write(to: folder.appendingPathComponent("manifest.json"))
        return (plan == nil ? "video.mp4" : "index.m3u8", resources)
    }

    private static func resources(for urlString: String, filterAds: Bool) async throws -> [HLSDownloadPlan.Resource] {
        try await downloadPlan(for: urlString, filterAds: filterAds).1
    }

    /// An HLS plan (nil for a direct MP4) and the files it needs.
    private static func downloadPlan(for urlString: String, filterAds: Bool) async throws -> (HLSDownloadPlan?, [HLSDownloadPlan.Resource]) {
        guard let url = URL(string: urlString) else { throw LibreTVError.invalidURL(urlString) }
        if url.path.lowercased().hasSuffix(".mp4") {
            return (nil, [HLSDownloadPlan.Resource(file: "video.mp4", url: urlString)])
        }
        var (text, base) = try await fetchPlaylist(url)
        if M3U8Rewriter.isMasterPlaylist(text) {
            guard let variant = HLSDownloadPlan.bestVariant(masterPlaylist: text, baseURL: base) else {
                throw LibreTVError.invalidResponse("播放列表里没有可下载的清晰度")
            }
            (text, base) = try await fetchPlaylist(variant)
        }
        if filterAds { text = M3U8AdFilter.stripAdGroups(text) }
        let plan = HLSDownloadPlan(mediaPlaylist: text, baseURL: base)
        guard !plan.resources.isEmpty else { throw LibreTVError.invalidResponse("播放列表是空的") }
        return (plan, plan.resources)
    }

    private static func fetchPlaylist(_ url: URL) async throws -> (String, URL) {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(HTTPClient.browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw LibreTVError.httpStatus(http.statusCode) }
        let text = String(decoding: data, as: UTF8.self)
        guard text.contains("#EXTM3U") else { throw LibreTVError.invalidResponse("这个来源的视频格式不支持下载") }
        return (text, response.url ?? url)
    }

    // MARK: Managing

    func delete(_ item: DownloadItem) {
        items.removeAll { $0.id == item.id }
        pending[item.id] = nil
        save()
        session.getAllTasks { tasks in
            tasks.filter { $0.taskDescription?.hasPrefix(item.id + "/") == true }.forEach { $0.cancel() }
        }
        try? FileManager.default.removeItem(at: Self.directory.appendingPathComponent(item.id))
        pump()
    }

    func retry(_ item: DownloadItem) {
        update(item.id) { $0.state = .queued }
        rounds[item.id] = 0
        pump()
    }

    /// Plays from local files; other downloaded episodes of the same source come along so 下一集 works offline.
    func playbackRequest(for item: DownloadItem, resumePosition: Double) async throws -> PlaybackRequest {
        let base = try await LocalMediaServer.shared.baseURL()
        var episodes = item.episodes
        for other in items where other.hit.id == item.hit.id && other.isDone && episodes.indices.contains(other.episodeIndex) {
            episodes[other.episodeIndex].url = base.appendingPathComponent(other.id).appendingPathComponent(other.entryFile).absoluteString
        }
        return PlaybackRequest(hit: item.hit, title: item.title, episodes: episodes, startIndex: item.episodeIndex, resumePosition: resumePosition)
    }

    // MARK: Engine

    /// Starts the next queued episode when nothing is downloading.
    private func pump() {
        guard !items.contains(where: { $0.state == .downloading }),
              let next = items.first(where: { $0.state == .queued }) else { return }
        start(next.id)
    }

    private func start(_ id: String) {
        let missing = missingResources(id)
        update(id) { $0.state = .downloading }
        guard !missing.isEmpty else {
            finish(id)
            return
        }
        pending[id] = missing.count
        failed[id] = 0
        rounds[id, default: 0] += 1
        for resource in missing {
            guard let url = URL(string: resource.url) else { continue }
            let task = session.downloadTask(with: url)
            task.taskDescription = "\(id)/\(resource.file)"
            task.resume()
        }
    }

    private func missingResources(_ id: String) -> [HLSDownloadPlan.Resource] {
        let folder = Self.directory.appendingPathComponent(id)
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let resources = try? JSONDecoder().decode([HLSDownloadPlan.Resource].self, from: data) else { return [] }
        return resources.filter { !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.file).path) }
    }

    /// After a relaunch: counts what's on disk and picks up tasks the system kept running.
    private func reconcile() async {
        let tasks = await session.allTasks
        var running: [String: Int] = [:]
        for task in tasks {
            if let id = task.taskDescription?.split(separator: "/").first.map(String.init) { running[id, default: 0] += 1 }
        }
        for item in items {
            let missing = missingResources(item.id).count
            update(item.id) { $0.doneCount = $0.fileCount - missing }
            guard item.state == .downloading else { continue }
            if let count = running[item.id] {
                pending[item.id] = count
                failed[item.id] = 0
            } else {
                start(item.id)
            }
        }
        pump()
    }

    fileprivate func fileFinished(_ id: String, bytes: Int64?) {
        guard items.contains(where: { $0.id == id }) else { return }
        if let bytes {
            update(id) {
                $0.doneCount = min($0.fileCount, $0.doneCount + 1)
                $0.bytes += bytes
            }
        } else {
            failed[id, default: 0] += 1
        }
        pending[id, default: 1] -= 1
        if pending[id] == 0 { roundEnded(id) }
    }

    private func roundEnded(_ id: String) {
        pending[id] = nil
        let missing = missingResources(id).count
        if missing == 0 {
            finish(id)
        } else if rounds[id, default: 0] < Self.maxRounds {
            start(id)
        } else {
            update(id) { $0.state = .failed("\(missing) 个片段下载失败") }
            save()
            pump()
        }
    }

    private func finish(_ id: String) {
        update(id) {
            $0.state = .done
            $0.doneCount = $0.fileCount
            $0.bytes = Self.folderSize(Self.directory.appendingPathComponent($0.id))
        }
        save()
        pump()
    }

    fileprivate func backgroundEventsFinished() {
        save()
        backgroundCompletion?()
        backgroundCompletion = nil
    }

    private func update(_ id: String, _ change: (inout DownloadItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
        if items[index].doneCount % 25 == 0 { save() }
    }

    private func save() {
        try? JSONEncoder().encode(items).write(to: Self.indexFile, options: .atomic)
    }

    private static func folderSize(_ folder: URL) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

/// URLSession calls back on its own queue; files must be moved before the callback returns.
private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var store: DownloadStore?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let description = downloadTask.taskDescription else { return }
        let parts = description.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { return }
        let folder = DownloadStore.directory.appendingPathComponent(parts[0], isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let destination = folder.appendingPathComponent(parts[1])
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.moveItem(at: location, to: destination)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let description = task.taskDescription else { return }
        let parts = description.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let file = DownloadStore.directory.appendingPathComponent(parts[0]).appendingPathComponent(parts[1])
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let succeeded = error == nil && size != nil
        Task { @MainActor in self.store?.fileFinished(parts[0], bytes: succeeded ? size : nil) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in self.store?.backgroundEventsFinished() }
    }
}
#endif
