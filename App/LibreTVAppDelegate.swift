#if os(iOS)
import UIKit

final class LibreTVAppDelegate: NSObject, UIApplicationDelegate {
    /// iOS wakes the app when background downloads finish; the store calls this handler once it has saved.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == DownloadStore.sessionIdentifier else {
            completionHandler()
            return
        }
        MainActor.assumeIsolated { DownloadStore.shared.backgroundCompletion = completionHandler }
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationLock.mask }
    }
}

/// Turns the screen to landscape while the player is open, and back to the usual orientations after.
@MainActor
enum OrientationLock {
    private static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
    static private(set) var mask: UIInterfaceOrientationMask = isPhone ? .allButUpsideDown : .all

    static func landscape() { apply(.landscape, request: .landscape) }

    /// The phone goes back upright; the iPad stays however it is held.
    static func release() { apply(isPhone ? .allButUpsideDown : .all, request: isPhone ? .portrait : nil) }

    private static func apply(_ newMask: UIInterfaceOrientationMask, request: UIInterfaceOrientationMask?) {
        mask = newMask
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            var controller = scene.keyWindow?.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
            // iPads in a resizable window can't be turned; the player still fills the window.
            if let request { scene.requestGeometryUpdate(.iOS(interfaceOrientations: request)) { _ in } }
        }
    }
}
#endif
