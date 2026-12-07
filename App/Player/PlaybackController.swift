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

    let request: PlaybackRequest
    private let app: AppModel
    private var loader: AdFilteringResourceLoader?
    private var usingAdFilter = false
    private var pendingSeek: Double?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var lastSaved = Date.distantPast

    var episodes: [Episode] { request.episodes }
    var currentEpisode: Episode { episodes[episodeIndex] }
    var hasNext: Bool { episodeIndex + 1 < episodes.count }

    init(request: PlaybackRequest, app: AppModel) {
        self.request = request
        self.app = app
        episodeIndex = min(max(0, request.startIndex), max(0, request.episodes.count - 1))
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        load(index: episodeIndex, resumeAt: request.resumePosition, adFilter: app.settings.filterAds)
    }

    func stop() {
        saveProgress()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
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
    }

    private func statusChanged(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            if let seek = pendingSeek {
                pendingSeek = nil
                player.seek(to: CMTime(seconds: seek, preferredTimescale: 600))
            }
        case .failed:
            if usingAdFilter {
                // The filtered path failed; fall back to the untouched stream.
                load(index: episodeIndex, resumeAt: pendingSeek ?? 0, adFilter: false)
            } else {
                errorMessage = item.error?.localizedDescription ?? "无法播放此视频，请尝试其他来源"
            }
        default:
            break
        }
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
            request.hit,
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
            items.append(item(.iTunesMetadataTrackSubTitle, "\(episodes[index].name) · \(request.hit.sourceName)"))
        }
        return items
    }
}
