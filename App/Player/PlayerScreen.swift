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

#endif

/// The system video view. tvOS uses its controls; iOS hides them and draws its own (see TouchPlayerScreen).
struct PlayerViewControllerRepresentable: UIViewControllerRepresentable {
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
        vc.showsPlaybackControls = false
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
    }
}
