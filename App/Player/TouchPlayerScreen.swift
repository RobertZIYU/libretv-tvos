#if os(iOS)
import AVKit
import LibreTVCore
import SwiftUI

/// iPhone and iPad player: opens straight into full-screen landscape. Tap shows the controls (episodes, next
/// episode, speed, AirPlay); they hide again after a few seconds of playback.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: PlaybackRequest
    @State private var controller: PlaybackController?
    @State private var clock: PlayerClock?
    @State private var controlsVisible = true
    @State private var showingEpisodes = false
    @State private var scrubPosition: Double?
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controller, let clock {
                PlayerViewControllerRepresentable(controller: controller)
                    .ignoresSafeArea()
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { setControls(visible: !controlsVisible) }
                if let message = controller.errorMessage {
                    errorPanel(message, controller)
                } else if controlsVisible {
                    controls(controller, clock)
                        .transition(.opacity)
                }
                if controller.errorMessage == nil, let message = controller.switchingMessage {
                    Label(message, systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 56)
                }
                if showingEpisodes {
                    episodePanel(controller)
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
        .animation(.easeInOut(duration: 0.25), value: showingEpisodes)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            OrientationLock.landscape()
            if controller == nil {
                let controller = PlaybackController(request: request, app: app)
                self.controller = controller
                clock = PlayerClock(player: controller.player)
            }
            scheduleHide()
        }
        .onDisappear {
            hideTask?.cancel()
            clock?.stop()
            controller?.stop()
            OrientationLock.release()
        }
    }

    // MARK: Controls

    private func controls(_ controller: PlaybackController, _ clock: PlayerClock) -> some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                topBar(controller, clock)
                Spacer()
                bottomBar(controller, clock)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            HStack(spacing: 56) {
                roundButton("gobackward.10", size: 26, label: "后退 10 秒") { clock.skip(-10) }
                roundButton(clock.isPlaying ? "pause.fill" : "play.fill", size: 40, label: clock.isPlaying ? "暂停" : "播放") { clock.togglePlay() }
                roundButton("goforward.10", size: 26, label: "前进 10 秒") { clock.skip(10) }
            }
        }
        .foregroundStyle(.white)
    }

    private func topBar(_ controller: PlaybackController, _ clock: PlayerClock) -> some View {
        HStack(spacing: 14) {
            roundButton("chevron.backward", size: 20, label: "关闭") { dismiss() }
            VStack(alignment: .leading, spacing: 2) {
                Text(request.title).font(.headline).lineLimit(1)
                Text((controller.episodes.count > 1 ? "\(controller.currentEpisode.name) · " : "") + controller.hit.sourceName)
                    .font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer()
            Menu {
                Picker("倍速", selection: Binding(get: { clock.rate }, set: { clock.rate = $0; scheduleHide() })) {
                    ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Text(rate == 1 ? "正常" : "\(rate.formatted())×").tag(rate)
                    }
                }
            } label: {
                Text(clock.rate == 1 ? "倍速" : "\(clock.rate.formatted())×")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            AirPlayButton()
                .frame(width: 44, height: 44)
            if controller.episodes.count > 1 {
                Button {
                    showingEpisodes = true
                    hideTask?.cancel()
                } label: {
                    Text("选集").font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                }
            }
        }
    }

    private func bottomBar(_ controller: PlaybackController, _ clock: PlayerClock) -> some View {
        HStack(spacing: 14) {
            if clock.duration > 0 {
                Text(Self.time(scrubPosition ?? clock.current)).monospacedDigit()
                Slider(
                    value: Binding(get: { scrubPosition ?? clock.current }, set: { scrubPosition = $0 }),
                    in: 0...clock.duration
                ) { editing in
                    if editing {
                        hideTask?.cancel()
                    } else if let target = scrubPosition {
                        clock.seek(to: target)
                        scrubPosition = nil
                        scheduleHide()
                    }
                }
                .tint(.white)
                Text(Self.time(clock.duration)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
            } else {
                Spacer()
            }
            if controller.hasNext {
                Button { controller.playNext() } label: {
                    Label("下一集", systemImage: "forward.end.fill").font(.subheadline.weight(.semibold))
                }
                .frame(minHeight: 44)
            }
        }
        .font(.caption)
    }

    private func roundButton(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: max(44, size * 1.6), height: max(44, size * 1.6))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    // MARK: Panels

    private func episodePanel(_ controller: PlaybackController) -> some View {
        HStack(spacing: 0) {
            Color.black.opacity(0.001)
                .onTapGesture { closeEpisodes() }
            VStack(alignment: .leading, spacing: 12) {
                Text("选集（\(controller.episodes.count)）").font(.headline)
                ScrollViewReader { proxy in
                    ScrollView {
                        EpisodeGrid(episodes: controller.episodes, current: controller.episodeIndex) { index in
                            controller.play(index: index)
                            closeEpisodes()
                        }
                        .padding(.bottom, 12)
                        .id("grid")
                    }
                    .onAppear { proxy.scrollTo("grid", anchor: .top) }
                }
            }
            .padding(20)
            .frame(width: 340)
            .frame(maxHeight: .infinity)
            .background(.ultraThinMaterial)
        }
        .ignoresSafeArea(edges: [.trailing, .vertical])
    }

    private func errorPanel(_ message: String, _ controller: PlaybackController) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.yellow)
            Text("播放失败").font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack(spacing: 12) {
                if controller.hasNext {
                    Button("播放下一集") { controller.playNext() }.touchButtonStyle()
                }
                Button("返回") { dismiss() }.touchButtonStyle(prominent: true)
            }
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }

    // MARK: Behavior

    private func setControls(visible: Bool) {
        if showingEpisodes { closeEpisodes(); return }
        controlsVisible = visible
        scheduleHide()
    }

    private func closeEpisodes() {
        showingEpisodes = false
        scheduleHide()
    }

    /// Controls fade out after a few seconds while the video plays, not while paused or scrubbing.
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, clock?.isPlaying == true, scrubPosition == nil, !showingEpisodes else { return }
            controlsVisible = false
        }
    }

    private static func time(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Position, length and play state of the player, for the custom controls.
@MainActor @Observable
final class PlayerClock {
    private(set) var current = 0.0
    private(set) var duration = 0.0
    private(set) var isPlaying = false
    /// Kept for every episode: the player starts each new one at its default rate.
    var rate: Float = 1 {
        didSet {
            player.defaultRate = rate
            if player.timeControlStatus != .paused { player.rate = rate }
        }
    }
    @ObservationIgnored private let player: AVPlayer
    @ObservationIgnored private var token: Any?

    init(player: AVPlayer) {
        self.player = player
        token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        if let token { player.removeTimeObserver(token) }
        token = nil
    }

    func togglePlay() {
        if player.timeControlStatus == .paused { player.playImmediately(atRate: rate) } else { player.pause() }
        refresh()
    }

    func seek(to seconds: Double) {
        current = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ delta: Double) {
        seek(to: min(max(0, current + delta), duration > 0 ? duration : .greatestFiniteMagnitude))
    }

    private func refresh() {
        let now = player.currentTime().seconds
        current = now.isFinite ? now : 0
        let length = player.currentItem?.duration.seconds ?? 0
        duration = length.isFinite ? length : 0
        isPlaying = player.timeControlStatus != .paused
    }
}

private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif
