import LibreTVCore
import SwiftUI

@main
struct LibreTVApp: App {
    @State private var app = AppModel()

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

    var body: some View {
        @Bindable var app = app
        TabView {
            Tab("首页", systemImage: "house") { RoutedStack { HomeView() } }
            Tab("搜索", systemImage: "magnifyingglass") { RoutedStack { SearchView() } }
            Tab("历史", systemImage: "clock") { RoutedStack { HistoryView() } }
            Tab("收藏", systemImage: "heart") { RoutedStack { FavoritesView() } }
            Tab("设置", systemImage: "gearshape") { RoutedStack { SettingsView() } }
        }
        .fullScreenCover(item: $app.nowPlaying) { request in
            PlayerScreen(request: request)
                .environment(app)
        }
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
