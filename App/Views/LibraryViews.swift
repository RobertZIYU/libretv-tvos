import LibreTVCore
import SwiftUI

struct HistoryLink: View {
    @Environment(AppModel.self) private var app
    let record: WatchRecord

    var body: some View {
        PosterLink(
            route: .detail(record.hit.detailRequest),
            title: record.hit.name,
            pic: record.hit.pic,
            subtitle: "\(record.episodeName) · \(record.hit.sourceName)",
            progress: record.progress
        )
        .contextMenu {
            Button("删除这条记录", role: .destructive) { app.removeHistory(record) }
        }
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var app
    #if os(tvOS)
    private static let deleteHint = "长按遥控器触控板可删除单条记录"
    #else
    private static let deleteHint = "长按海报可删除单条记录"
    #endif

    var body: some View {
        ScrollView {
            if app.history.isEmpty {
                EmptyState(systemImage: "clock", text: "还没有观看记录")
            } else {
                HStack {
                    Text(Self.deleteHint).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("清空历史", role: .destructive) { app.clearHistory() }
                }
                .padding(.horizontal, Layout.margin)
                PosterGrid(items: app.history) { HistoryLink(record: $0) }
            }
        }
    }
}

struct FavoritesView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            if app.favorites.isEmpty {
                EmptyState(systemImage: "heart", text: "在详情页点「收藏」后会出现在这里")
            } else {
                PosterGrid(items: app.favorites) { item in
                    PosterLink(
                        // Favorites synced from the desktop have no source yet: search for them instead.
                        route: item.hit.map { .detail($0.detailRequest) } ?? .search(item.title),
                        title: item.title,
                        pic: item.pic,
                        subtitle: [item.year, item.hit?.sourceName ?? item.typeName].compactMap { $0 }.joined(separator: " · ")
                    )
                    .contextMenu {
                        Button("取消收藏", role: .destructive) { app.removeFavorite(item.titleKey) }
                    }
                }
            }
        }
    }
}

struct EmptyState: View {
    let systemImage: String
    let text: String

    var body: some View {
        VStack(spacing: Layout.shelfSpacing / 2) {
            Image(systemName: systemImage).font(.system(size: Layout.emptyIconSize)).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Layout.margin)
        .padding(.top, Layout.emptyTopPadding)
    }
}
