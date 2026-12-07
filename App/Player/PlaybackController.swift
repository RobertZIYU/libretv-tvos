import AVFoundation
import AVKit
import LibreTVCore
import Observation

struct PlaybackRequest: Identifiable, Hashable {
    var hit: SearchHit
    var title: String
    var episodes: [Episode]
    var startIndex: Int
    var resumePosition: Double
    /// Other sources for the same title, tried in order when this one fails to play.
    var alternatives: [SearchHit] = []

    var id: String { "\(hit.id)#\(startIndex)" }
}

/// Owns the AVPlayer for one viewing session: ad-filtered loading with a direct fallback,
/// resume, progress saving, and autoplay of the next episode.
@MainActor
@Observable
final class PlaybackController {
    let player = AVPlayer()
    private(set) var episodeIndex: Int
    private(set) var errorMessage: String?
    private(set) var isNearEnd = false
    private(set) var switchingMessage: String?
    private(set) var hit: SearchHit
    private(set) var episodes: [Episode]

    let request: PlaybackRequest
    private let app: AppModel
    private var loader: AdFilteringResourceLoader?
    private var usingAdFilter = false
    private var pendingSeek: Double?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var lastSaved = Date.distantPast
    private var alternatives: [SearchHit]
    private var tried: Set<String> = []
    private var searchedForMore = false
    private var playedCurrentHit = false
    private var isStopped = false

    var currentEpisode: Episode { episodes[episodeIndex] }
    var hasNext: Bool { episodeIndex + 1 < episodes.count }

    init(request: PlaybackRequest, app: AppModel) {
        self.request = request
        self.app = app
        hit = request.hit
        episodes = request.episodes
        alternatives = request.alternatives
        tried = [request.hit.id]
        episodeIndex = min(max(0, request.startIndex), max(0, request.episodes.count - 1))
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        load(index: episodeIndex, resumeAt: request.resumePosition, adFilter: app.settings.filterAds)
    }

    func stop() {
        isStopped = true
        saveProgress()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = nil
    }

    func play(index: Int) {
        guard episodes.indices.contains(index) else { return }
        saveProgress()
        load(index: index, resumeAt: 0, adFilter: app.settings.filterAds)
    }

    func playNext() {
        play(index: episodeIndex + 1)
    }

    private func load(index: Int, resumeAt position: Double, adFilter: Bool) {
        episodeIndex = index
        errorMessage = nil
        isNearEnd = false
        guard let url = URL(string: episodes[index].url) else {
            errorMessage = "无效的播放地址"
            return
        }
        let isHLS = url.path.lowercased().hasSuffix(".m3u8")
        usingAdFilter = adFilter && isHLS
        let asset: AVURLAsset
        if usingAdFilter {
            let loader = AdFilteringResourceLoader()
            self.loader = loader
            asset = AVURLAsset(url: HLSProxyScheme.wrap(url))
            asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        } else {
            loader = nil
            asset = AVURLAsset(url: url)
        }
        let item = AVPlayerItem(asset: asset)
        item.externalMetadata = metadata(for: index)
        pendingSeek = position > 5 ? position : nil
        observe(item)
        player.replaceCurrentItem(with: item)
        player.play()
        saveProgress(force: true)
    }

    private func observe(_ item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.statusChanged(item) }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didFinishEpisode() }
        }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated { self?.playbackFailed(item, error: error) }
        }
    }

    private func statusChanged(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            switchingMessage = nil
            if !playedCurrentHit {
                playedCurrentHit = true
                app.recordPlayback(hit, succeeded: true)
            }
            if let seek = pendingSeek {
                pendingSeek = nil
                player.seek(to: CMTime(seconds: seek, preferredTimescale: 600))
            }
        case .failed:
            playbackFailed(item, error: item.error)
        default:
            break
        }
    }

    private func playbackFailed(_ item: AVPlayerItem, error: Error?) {
        guard item === player.currentItem, !isStopped else { return }
        let position = max(pendingSeek ?? 0, player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0)
        if usingAdFilter {
            // The filtered path failed; fall back to the untouched stream.
            load(index: episodeIndex, resumeAt: position, adFilter: false)
        } else {
            player.replaceCurrentItem(with: nil)
            if !playedCurrentHit { app.recordPlayback(hit, succeeded: false) }
            Task { await switchSource(resumeAt: position, lastError: error) }
        }
    }

    /// Plays the same episode from the next source that has it; shows an error once every source has failed.
    private func switchSource(resumeAt position: Double, lastError: Error?) async {
        let failedEpisode = currentEpisode.name
        let failedIndex = episodeIndex
        while !isStopped {
            if alternatives.isEmpty, !searchedForMore {
                searchedForMore = true
                switchingMessage = "这些来源都无法播放，正在搜索更多来源…"
                alternatives = await moreSources()
            }
            guard !alternatives.isEmpty else { break }
            let next = alternatives.removeFirst()
            tried.insert(next.id)
            switchingMessage = "\(hit.sourceName) 无法播放，正在换到 \(next.sourceName)…"
            let source = app.source(for: next)
            guard let detail = try? await withDeadline(seconds: 15, { try await self.app.cms.detail(vodId: next.vodId, source: source) }),
                  !isStopped else { continue }
            let index = detail.episodes.firstIndex { $0.name == failedEpisode }
                ?? (detail.episodes.indices.contains(failedIndex) ? failedIndex : nil)
            guard let index else { continue }
            hit = next
            playedCurrentHit = false
            episodes = detail.episodes
            load(index: index, resumeAt: position, adFilter: app.settings.filterAds)
            return
        }
        switchingMessage = nil
        guard !isStopped else { return }
        errorMessage = lastError.map { "所有来源都无法播放（\($0.localizedDescription)）" } ?? "所有来源都无法播放此视频"
    }

    /// Every enabled source, paused ones included, searched for this title; untried matches only, same year and best record first.
    private func moreSources() async -> [SearchHit] {
        let target = TitleMatching.normalize(request.title)
        let year = request.hit.year
        var found: [SearchHit] = []
        for await outcome in app.searchAll(request.title, includePaused: true) {
            found += outcome.hits.filter { TitleMatching.normalize($0.name) == target && !tried.contains($0.id) }
        }
        let ranked = app.ranked(found)
        return ranked.filter { $0.year == year } + ranked.filter { $0.year != year }
    }

    private func didFinishEpisode() {
        saveProgress(force: true)
        if app.settings.autoplayNext && hasNext {
            playNext()
        }
    }

    private func tick() {
        guard let item = player.currentItem else { return }
        let duration = item.duration.seconds
        let position = player.currentTime().seconds
        if duration.isFinite, duration > 0 {
            isNearEnd = hasNext && duration - position < 90
        }
        if Date().timeIntervalSince(lastSaved) > 5 { saveProgress() }
    }

    private func saveProgress(force: Bool = false) {
        guard force || player.timeControlStatus == .playing else { return }
        lastSaved = Date()
        let position = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        app.record(
            hit,
            episodeIndex: episodeIndex,
            episodeName: currentEpisode.name,
            position: position.isFinite ? position : 0,
            duration: duration.isFinite ? duration : 0
        )
    }

    private func metadata(for index: Int) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item.copy() as! AVMetadataItem // SAFETY: copy() of AVMutableMetadataItem always returns AVMetadataItem
        }
        var items = [item(.commonIdentifierTitle, request.title)]
        if episodes.count > 1 {
            items.append(item(.iTunesMetadataTrackSubTitle, "\(episodes[index].name) · \(hit.sourceName)"))
        }
        return items
    }
}
