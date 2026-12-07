#if os(iOS)
import UIKit

/// iOS wakes the app when background downloads finish; the store calls this handler once it has saved.
final class DownloadsAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == DownloadStore.sessionIdentifier else {
            completionHandler()
            return
        }
        MainActor.assumeIsolated { DownloadStore.shared.backgroundCompletion = completionHandler }
    }
}
#endif
