import LibreTVCore
import Observation
import SwiftUI

/// Pages through a Douban category; in 高清 mode only titles a source has in 1080P or better are kept.
@MainActor
@Observable
final class CategoryFeed {
    private(set) var items: [DoubanItem] = []
    private(set) var heights: [String: Int] = [:]
    private(set) var isLoading = false
    private(set) var failed = false
    private(set) var ended = false
    /// 高清 mode: titles checked so far.
    private(set) var checked = 0

    private var query = DoubanBrowseQuery()
    private var hdOnly = false
    private var start = 0
    private var seen = Set<String>()
    private var generation = 0
    private static let pageSize = 30

    func reset(_ query: DoubanBrowseQuery, hdOnly: Bool) {
        generation += 1
        self.query = query
        self.hdOnly = hdOnly
        items = []
        heights = [:]
        isLoading = false
        failed = false
        ended = false
        checked = 0
        start = 0
        seen = []
    }

    func retry(app: AppModel) async {
        failed = false
        await loadMore(app: app)
    }

    /// Loads the next page. 高清 mode keeps going (up to three pages) until a dozen new titles turned up.
    func loadMore(app: AppModel) async {
        guard !isLoading, !failed, !ended else { return }
        let current = generation
        isLoading = true
        defer { if current == generation { isLoading = false } }
        var added = 0
        for _ in 0..<(hdOnly ? 3 : 1) {
            let page: DoubanClient.BrowsePage
            do {
                page = try await app.douban.browse(query, start: start, count: Self.pageSize)
            } catch {
                if current == generation { failed = true }
                return
            }
            guard current == generation else { return }
            start += Self.pageSize
            // Douban sometimes returns a few short of a full page mid-list; only an empty page means the end.
            if page.fetched == 0 { ended = true }
            let fresh = page.items.filter { seen.insert($0.id).inserted }
            if hdOnly {
                added += await keepHighDefinition(fresh, app: app, generation: current)
            } else {
                items += fresh
                for item in fresh { heights[item.id] = app.quality.knownHeight(item) }
                added += fresh.count
            }
            guard current == generation, !ended, added < 12 else { return }
        }
    }

    /// Checks titles six at a time and shows each 1080P one as soon as it's confirmed.
    private func keepHighDefinition(_ candidates: [DoubanItem], app: AppModel, generation current: Int) async -> Int {
        let sources = app.searchableSources
        guard !sources.isEmpty else {
            ended = true
            return 0
        }
        let quality = app.quality
        var added = 0
        await withTaskGroup(of: (DoubanItem, Int).self) { group in
            var pending = candidates[...]
            func next() {
                guard let item = pending.popFirst() else { return }
                group.addTask { (item, await quality.height(of: item, sources: sources)) }
            }
            for _ in 0..<6 { next() }
            for await (item, height) in group {
                guard current == generation else {
                    group.cancelAll()
                    return
                }
                checked += 1
                if QualityMatching.isHighDefinition(height) {
                    items.append(item)
                    heights[item.id] = height
                    added += 1
                }
                next()
            }
        }
        quality.save()
        return added
    }
}

/// The category browser's choices and results. The 搜索 tab owns it, so typing a search and clearing it
/// brings back the same list instead of reloading it.
@MainActor
@Observable
final class CategoryState {
    var query: DoubanBrowseQuery
    var hdOnly: Bool
    let feed = CategoryFeed()
    var started = false

    static let storageKey = "category.state.v2"

    /// Reopens on the channel, sort and 画质 used last time.
    init() {
        let parts = (UserDefaults.standard.string(forKey: Self.storageKey) ?? "").split(separator: "|").map(String.init)
        let valid = parts.count == 3
        query = valid ? DoubanBrowseQuery(channel: parts[0], sort: .init(rawValue: parts[1]) ?? .relevance) : DoubanBrowseQuery()
        hdOnly = valid && parts[2] == "1"
    }
}

/// Douban channels with 画质/类型/地区/年代/平台 filters, shown on the 搜索 tab while nothing is typed.
/// 画质 keeps titles available in 1080P or better.
struct CategoryBrowser: View {
    @Environment(AppModel.self) private var app
    @Bindable var state: CategoryState

    private static let hdLabel = "1080P 及以上"

    private struct FeedKey: Equatable {
        var query: DoubanBrowseQuery
        var hdOnly: Bool
    }
    private var channel: DoubanChannel { DoubanChannel.named(state.query.channel) }

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.shelfVerticalPadding * 3) {
            channelPicker
            filterBar
            if state.hdOnly { hdNote }
            PosterGrid(items: state.feed.items) { item in
                DoubanCard(item: item, badge: badge(item))
                    .onAppear { if item.id == state.feed.items.last?.id { Task { await state.feed.loadMore(app: app) } } }
            }
            .padding(.horizontal, -Layout.margin)
            footer
        }
        .padding(.horizontal, Layout.margin)
        .padding(.bottom, Layout.sectionSpacing * 0.6)
        .task {
            // Not on every appearance: coming back from a detail page or a search keeps the list.
            guard !state.started else { return }
            state.started = true
            await reload()
        }
        .onChange(of: FeedKey(query: state.query, hdOnly: state.hdOnly)) { Task { await reload() } }
    }

    // MARK: Controls

    private var channelPicker: some View {
        Picker("分类", selection: Binding(get: { state.query.channel }, set: choose)) {
            ForEach(DoubanChannel.all) { Text($0.name).tag($0.id) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var filterBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Layout.shelfSpacing / 1.5) {
                menu("画质", value: state.hdOnly ? Self.hdLabel : nil, values: [Self.hdLabel], allowsAll: true) { state.hdOnly = $0 != nil }
                menu("排序", value: state.query.sort.name, values: DoubanBrowseQuery.Sort.allCases.map(\.name), allowsAll: false) { name in
                    state.query.sort = DoubanBrowseQuery.Sort.allCases.first { $0.name == name } ?? .relevance
                }
                ForEach(channel.filters, id: \.0) { filter, values in
                    menu(filter.rawValue, value: state.query[filter], values: values, allowsAll: true) { state.query[filter] = $0 }
                }
                if !state.query.filters.isEmpty || state.hdOnly {
                    Button("清除筛选", systemImage: "xmark") {
                        state.query.filters = [:]
                        state.hdOnly = false
                    }
                        .touchButtonStyle()
                }
            }
            .padding(.vertical, Layout.shelfVerticalPadding)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    /// A pull-down for one filter; its label shows the current choice.
    private func menu(_ label: String, value: String?, values: [String], allowsAll: Bool, set: @escaping (String?) -> Void) -> some View {
        Menu {
            if allowsAll {
                Button { set(nil) } label: { checkmarkLabel("全部", checked: value == nil) }
            }
            ForEach(values, id: \.self) { item in
                Button { set(item) } label: { checkmarkLabel(item, checked: item == value) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(value ?? label)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .fontWeight(value != nil && allowsAll ? .semibold : .regular)
        }
        #if os(iOS)
        .buttonStyle(.bordered)
        .tint(value != nil && allowsAll ? .accentColor : .secondary)
        #endif
    }

    @ViewBuilder
    private func checkmarkLabel(_ text: String, checked: Bool) -> some View {
        if checked { Label(text, systemImage: "checkmark") } else { Text(text) }
    }

    private var hdNote: some View {
        Text(hdStatus)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private var hdStatus: String {
        if app.searchableSources.isEmpty { return "需要先在设置里添加点播源。" }
        let found = "已检查 \(state.feed.checked) 部，\(state.feed.items.count) 部有 1080P 及以上的片源"
        if state.feed.isLoading { return "正在检测画质… \(found)" }
        return state.feed.checked > 0 ? found + "。4K 会标在海报上。" : "只显示你的点播源里有 1080P 及以上片源的影片，4K 会标在海报上。"
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        if state.feed.failed {
            HStack(spacing: 16) {
                Text("加载失败（豆瓣可能限流了）").foregroundStyle(.secondary)
                Button("重试") { Task { await state.feed.retry(app: app) } }.touchButtonStyle()
            }
            .frame(maxWidth: .infinity)
        } else if state.feed.isLoading || (!state.feed.ended && state.feed.items.isEmpty) {
            if state.feed.items.isEmpty && !state.hdOnly {
                PosterGrid(items: (0..<12).map(SkeletonID.init)) { _ in SkeletonPoster() }
                    .padding(.horizontal, -Layout.margin)
            } else {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(state.hdOnly ? "正在检测画质…" : "正在加载更多…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Layout.sectionSpacing)
            }
        } else if state.feed.ended {
            Text(state.feed.items.isEmpty ? (state.hdOnly ? "这类影片在你的点播源里没有找到 1080P 片源" : "没有符合条件的影片") : "已经到底了 · 共 \(state.feed.items.count) 部")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, Layout.sectionSpacing)
        } else if state.hdOnly {
            // Checking pauses after a few pages; ask before spending more requests.
            Button("继续查找更多高清影片") { Task { await state.feed.loadMore(app: app) } }
                .touchButtonStyle()
                .frame(maxWidth: .infinity)
                .padding(.vertical, Layout.sectionSpacing / 2)
        }
    }

    private func badge(_ item: DoubanItem) -> String? {
        let quality = state.feed.heights[item.id].flatMap { QualityMatching.isHighDefinition($0) ? VideoResolution.label($0) : nil }
        let rating = item.rating.map { "★ \($0)" }
        return [quality, rating].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }

    // MARK: State

    /// Switching channels starts its filters afresh (they differ per channel); sort and 画质 carry over.
    private func choose(_ id: String) {
        guard id != state.query.channel else { return }
        state.query = DoubanBrowseQuery(channel: id, sort: state.query.sort)
    }

    private func reload() async {
        UserDefaults.standard.set([state.query.channel, state.query.sort.rawValue, state.hdOnly ? "1" : "0"].joined(separator: "|"), forKey: CategoryState.storageKey)
        state.feed.reset(state.query, hdOnly: state.hdOnly)
        await state.feed.loadMore(app: app)
    }
}

private struct SkeletonID: Identifiable {
    let id: Int
}

private struct SkeletonPoster: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Layout.posterCorner)
            .fill(Color(white: 0.15))
            .aspectRatio(2 / 3, contentMode: .fit)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
