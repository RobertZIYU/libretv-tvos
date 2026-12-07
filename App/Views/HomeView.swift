import LibreTVCore
import Observation
import SwiftUI

/// Home rows for this launch and what each has loaded. Shared so scrolling away and back (or opening a detail
/// page) keeps the same titles; the next launch shuffles the rows and mixes in different films.
@MainActor
@Observable
final class HomeShelfStore {
    static let shared = HomeShelfStore()
    static let pageSize = 24

    let lineup: [HomeShelf]
    private(set) var items: [String: [DoubanItem]] = [:]
    private(set) var failed: Set<String> = []
    private var nextStart: [String: Int] = [:]
    private var ended: Set<String> = []
    private var loading: Set<String> = []
    /// The endless grid below the last row.
    let tail = CategoryFeed()
    var tailStarted = false

    private init() {
        var generator = SystemRandomNumberGenerator()
        lineup = HomeShelf.lineup(using: &generator)
    }

    func loadFirst(_ shelf: HomeShelf, douban: DoubanClient) async {
        guard items[shelf.id] == nil, loading.insert(shelf.id).inserted else { return }
        defer { loading.remove(shelf.id) }
        var generator = SystemRandomNumberGenerator()
        let deeperStart = HomeShelf.freshStart(pageSize: Self.pageSize, using: &generator)
        async let top = douban.items(for: shelf, start: 0, count: Self.pageSize)
        async let deeper = try? douban.items(for: shelf, start: deeperStart, count: Self.pageSize)
        do {
            let first = try await top
            items[shelf.id] = HomeShelf.mix(top: first, deeper: await deeper ?? [], using: &generator)
            nextStart[shelf.id] = Self.pageSize
            failed.remove(shelf.id)
        } catch {
            failed.insert(shelf.id)
        }
    }

    /// Next page when a row is scrolled to its end; titles already shown (e.g. mixed-in ones) are skipped.
    func loadMore(_ shelf: HomeShelf, douban: DoubanClient) async {
        guard !ended.contains(shelf.id), let start = nextStart[shelf.id], loading.insert(shelf.id).inserted else { return }
        defer { loading.remove(shelf.id) }
        guard let page = try? await douban.items(for: shelf, start: start, count: Self.pageSize) else { return }
        let known = Set((items[shelf.id] ?? []).map(\.id))
        let fresh = page.filter { !known.contains($0.id) }
        nextStart[shelf.id] = start + Self.pageSize
        if page.isEmpty { ended.insert(shelf.id) }
        items[shelf.id, default: []] += fresh
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    private let store = HomeShelfStore.shared

    var body: some View {
        ScrollView {
            // Lazy: each row fetches only when scrolled near, so the page keeps growing as you go down.
            LazyVStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                if app.sources.isEmpty {
                    NoSourcesBanner()
                }
                if !app.history.isEmpty {
                    ContinueWatchingShelf(records: Array(app.history.prefix(12)))
                }
                ForEach(store.lineup) { shelf in
                    DoubanShelf(shelf: shelf)
                }
                MoreToWatchGrid()
            }
            .padding(.vertical, Layout.sectionSpacing * 0.8)
        }
    }
}

/// After the last row: an endless grid of popular titles, so the home page never runs out.
private struct MoreToWatchGrid: View {
    @Environment(AppModel.self) private var app
    private let store = HomeShelfStore.shared

    var body: some View {
        let feed = store.tail
        VStack(alignment: .leading, spacing: Layout.shelfVerticalPadding * 2) {
            Text("更多好片").font(.title3.bold()).padding(.horizontal, Layout.margin)
            PosterGrid(items: feed.items) { item in
                DoubanCard(item: item)
                    .onAppear { if item.id == feed.items.last?.id { Task { await feed.loadMore(app: app) } } }
            }
            if feed.isLoading {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, Layout.sectionSpacing)
            } else if feed.failed {
                Button("加载失败，重试") { Task { await feed.retry(app: app) } }
                    .touchButtonStyle()
                    .frame(maxWidth: .infinity)
            }
        }
        .task {
            guard !store.tailStarted else { return }
            store.tailStarted = true
            feed.reset(DoubanBrowseQuery(channel: "movie", sort: .relevance), hdOnly: false)
            await feed.loadMore(app: app)
        }
    }
}

struct NoSourcesBanner: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("还没有点播源", systemImage: "antenna.radiowaves.left.and.right.slash")
                .font(.title3.bold())
            Text("LibreTV 不内置视频源。请到「设置」添加采集站 API、导入订阅链接，或连接你自己部署的 LibreTV 服务器。")
                .foregroundStyle(.secondary)
        }
        .padding(Layout.margin / 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Layout.posterCorner * 2.5))
        .padding(.horizontal, Layout.margin)
    }
}

/// A titled horizontal row of posters. `inset` lines the first poster up with the page's content margin.
struct PosterShelf<Content: View>: View {
    let title: String
    var inset: CGFloat = Layout.margin
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.shelfVerticalPadding * 2) {
            Text(title).font(.title3.bold()).padding(.horizontal, inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Layout.shelfSpacing) { content }
                    .padding(.horizontal, inset)
                    .padding(.vertical, Layout.shelfVerticalPadding)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }
}

struct ContinueWatchingShelf: View {
    let records: [WatchRecord]

    var body: some View {
        PosterShelf(title: "继续观看") {
            ForEach(records) { HistoryLink(record: $0).frame(width: Layout.posterWidth) }
        }
    }
}

struct DoubanShelf: View {
    @Environment(AppModel.self) private var app
    let shelf: HomeShelf
    private let store = HomeShelfStore.shared

    var body: some View {
        let items = store.items[shelf.id]
        // A filtered row Douban has nothing for is left out rather than shown empty.
        if items?.isEmpty != true {
            PosterShelf(title: shelf.name) {
                if let items {
                    ForEach(items) { item in
                        DoubanCard(item: item)
                            .frame(width: Layout.posterWidth)
                            .onAppear {
                                // Reaching the end of a row loads its next page.
                                if item.id == items.last?.id { Task { await store.loadMore(shelf, douban: app.douban) } }
                            }
                    }
                } else {
                    ForEach(0..<6, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Layout.posterCorner)
                            .fill(Color(white: 0.15))
                            .aspectRatio(2 / 3, contentMode: .fit)
                            .frame(width: Layout.posterWidth)
                            .overlay { if store.failed.contains(shelf.id) { Text("加载失败").foregroundStyle(.secondary) } }
                    }
                }
            }
            .task { await store.loadFirst(shelf, douban: app.douban) }
        }
    }
}

/// Tapping a Douban title searches the user's sources for it.
struct DoubanCard: View {
    let item: DoubanItem
    var badge: String??

    var body: some View {
        PosterLink(
            route: .search(item.title),
            title: item.title,
            pic: item.cover,
            badge: badge ?? item.rating.map { "★ \($0)" }
        )
    }
}
