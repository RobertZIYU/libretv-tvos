#if os(iOS)
import LibreTVCore
import SwiftUI

/// The iPhone's 我的 tab: history, favorites and downloads behind one switch.
struct LibraryHub: View {
    enum Page: String, CaseIterable {
        case history = "历史", favorites = "收藏", downloads = "下载"
    }

    @AppStorage("libraryPage") private var page: Page = .history

    var body: some View {
        Group {
            switch page {
            case .history: HistoryView()
            case .favorites: FavoritesView()
            case .downloads: DownloadsView()
            }
        }
        .safeAreaInset(edge: .top) {
            Picker("", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Layout.margin)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }
}

/// Downloaded and downloading episodes, grouped by title. Tap a finished one to play it offline.
struct DownloadsView: View {
    @Environment(AppModel.self) private var app
    private let store = DownloadStore.shared
    @State private var playError: String?

    var body: some View {
        let groups = Dictionary(grouping: store.items, by: { $0.hit.id })
            .values
            .map { $0.sorted { $0.episodeIndex < $1.episodeIndex } }
            .sorted { ($0.first?.createdAt ?? .distantPast) > ($1.first?.createdAt ?? .distantPast) }
        List {
            if groups.isEmpty {
                EmptyState(systemImage: "arrow.down.circle", text: "在详情页点「下载」，剧集就能在没网的时候看。")
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    LabeledContent("已用空间", value: Self.size(store.totalBytes))
                    if let free = Self.freeSpace {
                        LabeledContent("手机剩余", value: Self.size(free))
                    }
                } footer: {
                    Text("下载在后台进行，锁屏也会继续。插播广告在下载前就去掉了。")
                }
            }
            ForEach(groups, id: \.first!.id) { episodes in
                Section {
                    ForEach(episodes) { row($0) }
                } header: {
                    HStack(spacing: 12) {
                        PosterImage(url: episodes[0].pic, title: episodes[0].title)
                            .frame(width: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading) {
                            Text(episodes[0].title).font(.headline).foregroundStyle(.primary)
                            Text(episodes[0].hit.sourceName).font(.caption)
                        }
                    }
                    .textCase(nil)
                }
            }
        }
        .alert(playError ?? "", isPresented: Binding(get: { playError != nil }, set: { if !$0 { playError = nil } })) {
            Button("好") {}
        }
    }

    private func row(_ item: DownloadItem) -> some View {
        Button {
            play(item)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.episodes.count > 1 ? item.episodeName : "正片").foregroundStyle(.primary)
                    Text(status(item)).font(.caption).foregroundStyle(statusColor(item))
                }
                Spacer()
                switch item.state {
                case .done:
                    Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Color.accentColor)
                case .downloading:
                    ProgressRing(progress: item.progress).frame(width: 26, height: 26)
                case .queued:
                    Image(systemName: "clock").foregroundStyle(.secondary)
                case .failed:
                    Image(systemName: "arrow.clockwise.circle").font(.title2).foregroundStyle(.orange)
                }
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .swipeActions {
            Button("删除", role: .destructive) { store.delete(item) }
        }
        .contextMenu {
            Button("删除下载", role: .destructive) { store.delete(item) }
        }
    }

    private func status(_ item: DownloadItem) -> String {
        let total = item.expectedBytes.map { " / 约 \(Self.size($0))" } ?? ""
        switch item.state {
        case .done: return "已下载 · \(Self.size(item.bytes))"
        case .downloading: return "正在下载 \(Int(item.progress * 100))% · \(Self.size(item.bytes))\(total)"
        case .queued: return "等待下载" + (item.expectedBytes.map { " · 约 \(Self.size($0))" } ?? "")
        case .failed(let reason): return "\(reason)，点一下重试"
        }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func statusColor(_ item: DownloadItem) -> Color {
        if case .failed = item.state { return .orange }
        return .secondary
    }

    private func play(_ item: DownloadItem) {
        switch item.state {
        case .done:
            let record = app.watchRecord(forAnyOf: [item.hit])
            let resume = record?.episodeIndex == item.episodeIndex ? record?.position ?? 0 : 0
            Task {
                do {
                    app.nowPlaying = try await store.playbackRequest(for: item, resumePosition: resume)
                } catch {
                    playError = "无法播放：\(error.localizedDescription)"
                }
            }
        case .failed:
            store.retry(item)
        default:
            break
        }
    }

    private static var freeSpace: Int64? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

private struct ProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 3)
            Circle()
                .trim(from: 0, to: max(0.02, progress))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: progress)
        }
    }
}

/// Choose which episodes to download from a detail page.
struct DownloadPickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let hit: SearchHit
    let title: String
    let pic: String?
    let episodes: [Episode]

    @State private var selection: Set<Int> = []
    @State private var isWorking = false
    @State private var problems: [String] = []
    @State private var measuring: Set<Int> = []
    private let store = DownloadStore.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("下载在后台进行，锁屏也会继续。视频会先去掉插播广告。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.episodeMinWidth), spacing: 8)], spacing: 8) {
                        ForEach(Array(episodes.enumerated()), id: \.offset) { index, episode in
                            cell(index, episode)
                        }
                    }
                    ForEach(problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
                }
                .padding(Layout.margin)
            }
            .navigationTitle("下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(selection.count == available.count ? "全不选" : "全选") {
                        selection = selection.count == available.count ? [] : Set(available)
                    }
                    .disabled(available.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    start()
                } label: {
                    Group {
                        if isWorking { ProgressView() } else { Text(buttonTitle) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selection.isEmpty || isWorking)
                .padding(Layout.margin)
                .background(.bar)
            }
        }
        .onAppear {
            if episodes.count == 1, available == [0] { selection = [0] }
        }
        .task(id: selection) { await measureSelection() }
    }

    private var buttonTitle: String {
        guard !selection.isEmpty else { return "选择要下载的剧集" }
        let count = episodes.count > 1 ? "下载 \(selection.count) 集" : "下载"
        let known = selection.compactMap { store.estimates[episodes[$0].url] }
        guard !known.isEmpty else { return measuring.isEmpty ? count : "\(count) · 正在估算大小…" }
        // Episodes not measured yet are assumed to be the size of the ones that were.
        let total = known.reduce(0, +) / Int64(known.count) * Int64(selection.count)
        return "\(count) · 约 \(DownloadsView.size(total))"
    }

    /// Measures selected episodes a few at a time; each takes a playlist and five one-byte requests.
    private func measureSelection() async {
        let todo = selection.sorted().filter { store.estimates[episodes[$0].url] == nil }.prefix(6)
        measuring = Set(todo)
        await withTaskGroup(of: Void.self) { group in
            for index in todo {
                let url = episodes[index].url
                let filterAds = app.settings.filterAds
                group.addTask { _ = await store.estimateSize(of: url, filterAds: filterAds) }
            }
        }
        measuring = []
    }

    private var available: [Int] {
        episodes.indices.filter { store.item(for: hit, episode: $0) == nil }
    }

    private func cell(_ index: Int, _ episode: Episode) -> some View {
        let existing = store.item(for: hit, episode: index)
        let chosen = selection.contains(index)
        return Button {
            if chosen { selection.remove(index) } else { selection.insert(index) }
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Text(episodes.count > 1 ? episode.name : "正片").lineLimit(1)
                    if let existing {
                        Image(systemName: existing.isDone ? "checkmark.circle.fill" : "arrow.down.circle")
                            .font(.caption)
                    }
                }
                if let size = existing?.expectedBytes ?? store.estimates[episode.url] {
                    Text(DownloadsView.size(size)).font(.caption2).foregroundStyle(.secondary)
                } else if measuring.contains(index) {
                    Text("估算中").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(chosen ? .accentColor : nil)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: chosen ? 2 : 0))
        .disabled(existing != nil)
    }

    private func start() {
        isWorking = true
        Task {
            problems = await store.download(hit: hit, title: title, pic: pic, episodes: episodes,
                                            indices: selection.sorted(), filterAds: app.settings.filterAds)
            isWorking = false
            if problems.isEmpty { dismiss() } else { selection = [] }
        }
    }
}
#endif
