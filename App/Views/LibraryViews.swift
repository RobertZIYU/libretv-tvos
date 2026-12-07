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

    var body: some View {
        ScrollView {
            if app.history.isEmpty {
                EmptyState(systemImage: "clock", text: "还没有观看记录")
            } else {
                HStack {
                    Text("长按遥控器触控板可删除单条记录").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("清空历史", role: .destructive) { app.clearHistory() }
                }
                .padding(.horizontal, 80)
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
                PosterGrid(items: app.favorites) { hit in
                    PosterLink(
                        route: .detail(hit.detailRequest),
                        title: hit.name,
                        pic: hit.pic,
                        subtitle: [hit.year, hit.sourceName].compactMap { $0 }.joined(separator: " · ")
                    )
                    .contextMenu {
                        Button("取消收藏", role: .destructive) { app.toggleFavorite(hit) }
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
        VStack(spacing: 24) {
            Image(systemName: systemImage).font(.system(size: 90)).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 200)
    }
}
