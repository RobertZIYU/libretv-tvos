import AppKit
import WebKit

/// Runs the bundled LibreTV server while the app is open and shows the TV-style UI in its own window.
final class AppDelegate: NSObject, NSApplicationDelegate, WKUIDelegate, WKNavigationDelegate {
    private let home = URL(string: "http://127.0.0.1:18080/autologin.html")!
    private var server: Process?
    private var termSource: DispatchSourceSignal?
    private var window: NSWindow!
    private var webView: WKWebView!

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { NSApp.terminate(nil) }
        term.resume()
        termSource = term
        startServer()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        guard let server, server.isRunning else { return }
        server.terminationHandler = nil
        server.terminate()
        // Quit promptly: give the server 2 seconds, then force it.
        let deadline = Date().addingTimeInterval(2)
        while server.isRunning && Date() < deadline { usleep(50_000) }
        if server.isRunning { kill(server.processIdentifier, SIGKILL) }
    }

    // MARK: Server

    private func startServer() {
        let resources = Bundle.main.resourceURL!
        let process = Process()
        process.executableURL = resources.appendingPathComponent("node/node")
        process.arguments = ["launcher.js"]
        process.currentDirectoryURL = resources
        process.environment = ProcessInfo.processInfo.environment.merging([
            "LTV_NO_BROWSER": "1",
            "LTV_PARENT_PID": String(ProcessInfo.processInfo.processIdentifier),
        ]) { $1 }
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/LibreTV.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        if let handle = try? FileHandle(forWritingTo: log) {
            process.standardOutput = handle
            process.standardError = handle
        }
        process.terminationHandler = { _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
        do {
            try process.run()
            server = process
        } catch {
            fail("无法启动 LibreTV：\(error.localizedDescription)")
            return
        }
        Task { await loadWhenReady() }
    }

    private func loadWhenReady() async {
        let status = URL(string: "http://127.0.0.1:18080/api/status")!
        for _ in 0..<150 {
            if let (_, response) = try? await URLSession.shared.data(from: status),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                webView.load(URLRequest(url: home))
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        fail("LibreTV 启动超时。日志在 ~/Library/Logs/LibreTV.log")
    }

    // MARK: Window

    private func buildWindow() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.isElementFullscreenEnabled = true
        webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.setValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(Self.splash, baseURL: nil)

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "LibreTV"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.043, green: 0.043, blue: 0.051, alpha: 1)
        window.minSize = NSSize(width: 900, height: 600)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentView = webView
        window.center()
        window.setFrameAutosaveName("LibreTVMain")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private static let splash = """
    <html><body style="margin:0;height:100vh;display:flex;align-items:center;justify-content:center;background:#0b0b0d;
    color:#777;font:15px -apple-system,'PingFang SC',sans-serif">正在启动 LibreTV……</body></html>
    """

    // Links that want a new window open in the default browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.load(URLRequest(url: home))
    }

    @objc private func reload() { webView.load(URLRequest(url: home)) }
    @objc private func goBack() { webView.goBack() }
    @objc private func goForward() { webView.goForward() }

    private func fail(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
        NSApp.terminate(nil)
    }

    // MARK: Menu

    private func buildMenu() {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let root = NSMenuItem()
            root.submenu = menu
            main.addItem(root)
        }
        func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        submenu("LibreTV", [
            item("隐藏 LibreTV", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("退出 LibreTV", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("编辑", [
            item("撤销", Selector(("undo:")), "z"),
            item("重做", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("剪切", #selector(NSText.cut(_:)), "x"),
            item("拷贝", #selector(NSText.copy(_:)), "c"),
            item("粘贴", #selector(NSText.paste(_:)), "v"),
            item("全选", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("显示", [
            item("返回", #selector(goBack), "["),
            item("前进", #selector(goForward), "]"),
            item("回到首页", #selector(reload), "r"),
            .separator(),
            item("进入全屏幕", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        submenu("窗口", [
            item("最小化", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("关闭", #selector(NSWindow.performClose(_:)), "w"),
        ])
        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
