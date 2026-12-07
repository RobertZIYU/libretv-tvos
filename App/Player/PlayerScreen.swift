import AVKit
import LibreTVCore
import SwiftUI

#if os(tvOS)
/// Full-screen player using the system AVPlayerViewController (Siri Remote scrubbing, info panel, audio menus).
struct PlayerScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: PlaybackRequest
    @State private var controller: PlaybackController?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controller {
                if let message = controller.errorMessage {
                    // The player view is removed so it can't keep the remote's focus away from the buttons.
                    errorOverlay(message)
                        .onExitCommand { dismiss() }
                } else {
                    PlayerViewControllerRepresentable(controller: controller)
                        .ignoresSafeArea()
                }
                if controller.errorMessage == nil, let message = controller.switchingMessage {
                    Label(message, systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout)
                        .padding(.horizontal, 36)
                        .padding(.vertical, 20)
                        .background(.regularMaterial, in: Capsule())
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 60)
                }
            }
        }
        .onAppear {
            if controller == nil { controller = PlaybackController(request: request, app: app) }
        }
        .onDisappear { controller?.stop() }
    }

    private func errorOverlay(_ message: String) -> some View {
        VStack(spacing: 30) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 80)).foregroundStyle(.yellow)
            Text("播放失败").font(.title2.bold())
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 1000)
            HStack(spacing: 40) {
                if let controller, controller.hasNext {
                    Button("播放下一集") { controller.playNext() }
                }
                Button("返回") { dismiss() }
            }
        }
        .padding(80)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 40))
    }
}

#else
/// iPhone player page: video on top (the system full-screen button rotates it to landscape), episodes below.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: PlaybackRequest
    @State private var controller: PlaybackController?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭")
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.title).font(.headline).lineLimit(1)
                    if let controller {
                        Text((controller.episodes.count > 1 ? "\(controller.currentEpisode.name) · " : "") + controller.hit.sourceName)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 8)

            ZStack {
                Color.black
                if let controller {
                    if let message = controller.errorMessage {
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.title).foregroundStyle(.yellow)
                            Text("播放失败").font(.headline)
                            Text(message).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .padding()
                    } else {
                        PlayerViewControllerRepresentable(controller: controller)
                    }
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)

            if let controller {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if controller.errorMessage == nil, let message = controller.switchingMessage {
                            Label(message, systemImage: "arrow.triangle.2.circlepath").font(.footnote).foregroundStyle(.secondary)
                        }
                        if controller.hasNext {
                            Button { controller.playNext() } label: {
                                Label("下一集", systemImage: "forward.end.fill")
                            }
                            .touchButtonStyle()
                        }
                        if controller.episodes.count > 1 {
                            Text("选集（\(controller.episodes.count)）").font(.headline)
                            EpisodeGrid(episodes: controller.episodes, current: controller.episodeIndex) { controller.play(index: $0) }
                        }
                    }
                    .padding(Layout.margin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
        .background(Color(white: 0.06).ignoresSafeArea())
        .onAppear {
            if controller == nil { controller = PlaybackController(request: request, app: app) }
        }
        .onDisappear { controller?.stop() }
    }
}
#endif

private struct PlayerViewControllerRepresentable: UIViewControllerRepresentable {
    let controller: PlaybackController

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = controller.player
        update(vc)
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        update(vc)
    }

    private func update(_ vc: AVPlayerViewController) {
        #if os(tvOS)
        let controller = controller
        var items: [UIMenuElement] = []
        if controller.episodes.count > 1 {
            let episodeActions = controller.episodes.enumerated().map { index, episode in
                UIAction(
                    title: episode.name,
                    state: index == controller.episodeIndex ? .on : .off
                ) { _ in
                    Task { @MainActor in controller.play(index: index) }
                }
            }
            items.append(UIMenu(title: "选集", image: UIImage(systemName: "list.number"), children: episodeActions))
        }
        if controller.hasNext {
            items.append(UIAction(title: "下一集", image: UIImage(systemName: "forward.end.fill")) { _ in
                Task { @MainActor in controller.playNext() }
            })
        }
        vc.transportBarCustomMenuItems = items

        if controller.isNearEnd {
            vc.contextualActions = [
                UIAction(title: "下一集", image: UIImage(systemName: "forward.end.fill")) { _ in
                    Task { @MainActor in controller.playNext() }
                },
            ]
        } else {
            vc.contextualActions = []
        }
        #else
        vc.entersFullScreenWhenPlaybackBegins = false
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
    }
}
