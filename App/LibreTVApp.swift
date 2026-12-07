import AVFoundation
import LibreTVCore
import SwiftUI

@main
struct LibreTVApp: App {
    @State private var app = AppModel()
    #if os(iOS)
    @UIApplicationDelegateAdaptor(DownloadsAppDelegate.self) private var downloadsDelegate
    #endif

    init() {
        // Sound even with the ring/silent switch off, and keeps playing in Picture in Picture.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
        }
    }
}

enum Route: Hashable {
    case search(String)
    case detail(DetailRequest)
}

struct DetailRequest: Hashable {
    var title: String
    var pic: String?
    var hits: [SearchHit]
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var app = app
        Group {
            if app.sync.isPickingAccount {
                AccountPickerView()
            } else {
                tabs
            }
        }
        .fullScreenCover(item: $app.nowPlaying) { request in
            PlayerScreen(request: request)
                .environment(app)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .inactive { Task { await app.sync.syncNow() } }
        }
        .task {
            // Picks up progress made on another device while this one stays open.
            while !Task.isCancelled {
                await app.sync.syncNow()
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    private var tabs: some View {
        TabView {
            Tab("首页", systemImage: "house") { RoutedStack { HomeView() } }
            Tab("搜索", systemImage: "magnifyingglass") { RoutedStack { SearchView() } }
            #if os(iOS)
            // A phone fits fewer tabs: history, favorites and downloads share one.
            Tab("我的", systemImage: "rectangle.stack") { RoutedStack { LibraryHub() } }
            #else
            Tab("历史", systemImage: "clock") { RoutedStack { HistoryView() } }
            Tab("收藏", systemImage: "heart") { RoutedStack { FavoritesView() } }
            #endif
            Tab("设置", systemImage: "gearshape") { RoutedStack { SettingsView() } }
        }
        #if os(iOS)
        // iPad: a tab bar that can open into a sidebar; iPhone keeps the bottom tab bar.
        .tabViewStyle(.sidebarAdaptable)
        #endif
    }
}

/// A NavigationStack that knows every app route, so any tab can push search results or a detail page.
struct RoutedStack<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            content
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .search(let query): SearchResultsView(query: query)
                    case .detail(let request): DetailView(request: request)
                    }
                }
        }
    }
}

extension SearchGroup {
    var detailRequest: DetailRequest { DetailRequest(title: title, pic: pic, hits: hits) }
}

extension SearchHit {
    var detailRequest: DetailRequest { DetailRequest(title: name, pic: pic, hits: [self]) }
}
