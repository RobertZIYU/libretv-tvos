import LibreTVCore
import SwiftUI

/// The Search tab: search box (debounced so every keystroke doesn't hit every source); with nothing typed,
/// recent searches and the category browser.
struct SearchView: View {
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @State private var model = SearchModel()
    @State private var categories = CategoryState()

    var body: some View {
        ScrollView {
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                VStack(alignment: .leading, spacing: Layout.sectionSpacing * 0.8) {
                    SearchHistoryList { text = $0 }
                    CategoryBrowser(state: categories)
                }
                .padding(.top, Layout.shelfVerticalPadding * 2)
            } else {
                SearchResultsContent(model: model)
            }
        }
        #if os(iOS)
        .navigationTitle("搜索")
        // Always visible: with the categories below, a pull-to-reveal search bar is easy to miss.
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "片名、演员")
        #else
        .searchable(text: $text, prompt: "片名、演员")
        #endif
        .task(id: text) {
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            model.search(text, app: app)
        }
    }
}

/// Search results pushed from elsewhere (e.g. tapping a Douban title).
struct SearchResultsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let query: String
    @State private var model = SearchModel()

    var body: some View {
        ScrollView {
            Text("搜索：\(query)").font(.title2.bold()).padding(.horizontal, Layout.margin).frame(maxWidth: .infinity, alignment: .leading)
            SearchResultsContent(model: model, onBack: { dismiss() })
        }
        .onAppear { model.search(query, app: app) }
    }
}

struct SearchResultsContent: View {
    @Environment(AppModel.self) private var app
    let model: SearchModel
    /// Pushed results need something focusable while empty: tvOS's Back button does nothing on a screen with no focus.
    var onBack: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if app.enabledSources.isEmpty {
                NoSourcesBanner()
                backButton.padding(.horizontal, Layout.margin)
            } else {
                status
                PosterGrid(items: model.groups) { group in
                    PosterLink(
                        route: .detail(group.detailRequest),
                        title: group.title,
                        pic: group.pic,
                        subtitle: [group.year, group.typeName].compactMap { $0 }.joined(separator: " · "),
                        badge: group.hits.count > 1 ? "\(group.hits.count) 个来源" : group.hits.first?.sourceName
                    )
                }
            }
        }
    }

    private var status: some View {
        #if os(tvOS)
        let layout = AnyLayout(HStackLayout(spacing: 20))
        #else
        let layout = AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        #endif
        return layout {
            if model.isSearching {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("正在搜索 \(model.finishedSources)/\(model.totalSources) 个来源…")
                }
            } else if !model.query.isEmpty {
                Text(model.groups.isEmpty ? "没有找到「\(model.query)」" : "找到 \(model.groups.count) 个结果")
                if !model.failures.isEmpty {
                    Text("· \(model.failures.count) 个来源失败").foregroundStyle(.secondary)
                }
                if !app.pausedSources.isEmpty {
                    Text("· \(app.pausedSources.count) 个来源连续失败，已暂停").foregroundStyle(.secondary)
                }
            }
            if model.groups.isEmpty {
                backButton.touchButtonStyle()
            }
        }
        .font(.callout)
        .padding(.horizontal, Layout.margin)
    }

    @ViewBuilder
    private var backButton: some View {
        if let onBack {
            Button(action: onBack) { Label("返回", systemImage: "chevron.backward") }
        }
    }
}

private struct SearchHistoryList: View {
    @Environment(AppModel.self) private var app
    let select: (String) -> Void

    var body: some View {
        if !app.searchHistory.isEmpty {
            VStack(alignment: .leading, spacing: Layout.shelfSpacing / 2) {
                HStack {
                    Text("最近搜索").font(.title3.bold())
                    Spacer()
                    Button("清除") { app.clearSearchHistory() }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: Layout.shelfSpacing / 2) {
                        ForEach(app.searchHistory, id: \.self) { term in
                            Button(term) { select(term) }.touchButtonStyle()
                        }
                    }
                    .padding(.vertical, Layout.shelfVerticalPadding)
                }
                .scrollClipDisabled()
            }
            .padding(.horizontal, Layout.margin)
        }
    }
}
