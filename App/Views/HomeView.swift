import LibreTVCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                if app.sources.isEmpty {
                    NoSourcesBanner()
                }
                if !app.history.isEmpty {
                    ContinueWatchingShelf(records: Array(app.history.prefix(12)))
                }
                ForEach(DoubanCategory.homeShelves) { category in
                    DoubanShelf(category: category)
                }
            }
            .padding(.vertical, Layout.sectionSpacing * 0.8)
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
    let category: DoubanCategory
    @State private var items: [DoubanItem] = []
    @State private var failed = false

    var body: some View {
        PosterShelf(title: category.name) {
            if items.isEmpty {
                ForEach(0..<6, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: Layout.posterCorner)
                        .fill(Color(white: 0.15))
                        .aspectRatio(2 / 3, contentMode: .fit)
                        .frame(width: Layout.posterWidth)
                        .overlay { if failed { Text("加载失败").foregroundStyle(.secondary) } }
                }
            }
            ForEach(items) { DoubanCard(item: $0).frame(width: Layout.posterWidth) }
        }
        .task {
            guard items.isEmpty else { return }
            do {
                items = try await app.douban.recommend(category)
            } catch {
                failed = true
            }
        }
    }
}

/// Tapping a Douban title searches the user's sources for it.
struct DoubanCard: View {
    let item: DoubanItem

    var body: some View {
        PosterLink(
            route: .search(item.title),
            title: item.title,
            pic: item.cover,
            badge: item.rating.map { "★ \($0)" }
        )
    }
}
