import LibreTVCore
import SwiftUI

/// Poster, info, source picker and episode grid for one title. Every source is probed on open: playable ones
/// are listed fastest first and picked by default, ones that can't play here are hidden.
struct DetailView: View {
    @Environment(AppModel.self) private var app
    let request: DetailRequest

    @State private var hits: [SearchHit] = []
    @State private var selected: SearchHit?
    @State private var detail: VideoDetail?
    @State private var loadError: String?
    @State private var isLoading = false
    @State private var isFindingSources = false
    @State private var detailCache: [String: VideoDetail] = [:]
    @State private var probes: [String: ProbeResult] = [:]
    @State private var userPicked = false
    @State private var showUnplayable = false
    @State private var searchedForMore = false
    @State private var showDownloads = false

    private var title: String { detail?.title ?? selected?.name ?? request.title }
    /// This title's history entry, from whichever source it was watched; resuming works on any source.
    private var record: WatchRecord? { app.watchRecord(forAnyOf: hits) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                header
                if hits.count > 1 || !unplayableHits.isEmpty { sourcePicker }
                episodesSection
                if let desc = detail?.desc, !desc.isEmpty {
                    Text(desc)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(8)
                        .focusable()
                }
                RelatedShelves(title: request.title, year: selected?.year ?? request.hits.first?.year)
            }
            .padding(.horizontal, Layout.margin)
            .padding(.vertical, Layout.sectionSpacing * 0.8)
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            guard hits.isEmpty else { return }
            hits = request.hits
            let preferred = record.flatMap { r in hits.first { $0.id == r.id } } ?? hits.first
            async let shown: Void = { if let preferred { await select(preferred) } }()
            await probe(hits)
            await shown
        }
    }

    // MARK: Header

    private var poster: some View {
        PosterImage(url: detail?.cover ?? selected?.pic ?? request.pic, title: title)
            .clipShape(RoundedRectangle(cornerRadius: Layout.posterCorner * 1.3))
    }

    @ViewBuilder
    private var info: some View {
        Text(title).font(.title.bold()).lineLimit(2)
        Text(metaLine).foregroundStyle(.secondary)
        if let director = detail?.director { infoRow("导演", director) }
        if let actor = detail?.actor { infoRow("主演", actor) }
    }

    @ViewBuilder
    private var loadErrorLabel: some View {
        if let loadError {
            Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private var header: some View {
        #if os(tvOS)
        HStack(alignment: .top, spacing: 60) {
            poster.frame(width: 360)
            VStack(alignment: .leading, spacing: 24) {
                info
                actionButtons.padding(.top, 20)
                loadErrorLabel
            }
        }
        #else
        if Layout.isPad {
            HStack(alignment: .top, spacing: 28) {
                poster.frame(width: 220)
                VStack(alignment: .leading, spacing: 12) {
                    info
                    actionButtons.frame(maxWidth: 520).padding(.top, 8)
                    loadErrorLabel
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    poster.frame(width: 120)
                    VStack(alignment: .leading, spacing: 8) { info }
                        .font(.subheadline)
                }
                actionButtons
                loadErrorLabel
            }
        }
        #endif
    }

    private var metaLine: String {
        let source = selected
        return [detail?.year ?? source?.year, detail?.area ?? source?.area, detail?.typeName ?? source?.typeName, detail?.remarks ?? source?.remarks]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        (Text("\(label)：").bold() + Text(value)).font(.callout).lineLimit(2)
    }

    private var actionButtons: some View {
        #if os(tvOS)
        HStack(spacing: 30) {
            playButton
            favoriteButton
            findMoreButton
        }
        #else
        VStack(spacing: 10) {
            playButton.frame(maxWidth: .infinity)
            HStack(spacing: 10) {
                favoriteButton
                downloadButton
                findMoreButton
            }
        }
        .sheet(isPresented: $showDownloads) {
            if let selected, let episodes = detail?.episodes {
                DownloadPickerSheet(hit: selected, title: title, pic: detail?.cover ?? selected.pic ?? request.pic, episodes: episodes)
                    .environment(app)
            }
        }
        #endif
    }

    @ViewBuilder
    private var playButton: some View {
        if let episodes = detail?.episodes, !episodes.isEmpty {
            let resuming = record.flatMap { episodes.indices.contains($0.episodeIndex) ? $0 : nil }
            Button {
                if let resuming { play(index: resuming.episodeIndex, resume: resuming.position) } else { play(index: 0, resume: 0) }
            } label: {
                Group {
                    if let resuming {
                        Label("继续 \(resuming.episodeName) \(Self.clock(resuming.position))", systemImage: "play.fill")
                    } else {
                        Label(episodes.count > 1 ? "播放 \(episodes[0].name)" : "播放", systemImage: "play.fill")
                    }
                }
                .lineLimit(1)
                .touchFill()
            }
            .touchButtonStyle(prominent: true)
        } else if isLoading {
            ProgressView()
        }
    }

    @ViewBuilder
    private var favoriteButton: some View {
        if let selected {
            Button {
                app.toggleFavorite(selected)
            } label: {
                Label(app.isFavorite(selected) ? "已收藏" : "收藏", systemImage: app.isFavorite(selected) ? "heart.fill" : "heart")
                    .lineLimit(1)
                    .touchFill()
            }
            .touchButtonStyle()
        }
    }

    private var findMoreButton: some View {
        Button {
            Task { await findMoreSources() }
        } label: {
            Group {
                if isFindingSources {
                    ProgressView()
                } else {
                    Label(Self.findMoreTitle, systemImage: "arrow.triangle.2.circlepath").lineLimit(1)
                }
            }
            .touchFill()
        }
        .touchButtonStyle()
        .disabled(isFindingSources)
    }

    #if os(iOS)
    private var downloadButton: some View {
        Button {
            showDownloads = true
        } label: {
            Label("下载", systemImage: "arrow.down.circle").lineLimit(1).touchFill()
        }
        .touchButtonStyle()
        .disabled(selected == nil || detail?.episodes.isEmpty != false)
    }

    /// Episode index → symbol for ones downloaded (or downloading) from the selected source.
    private var downloadMarks: [Int: String] {
        guard let selected else { return [:] }
        var marks: [Int: String] = [:]
        for item in DownloadStore.shared.items where item.hit.id == selected.id {
            marks[item.episodeIndex] = item.isDone ? "arrow.down.circle.fill" : "arrow.down.circle"
        }
        return marks
    }
    #endif

    #if os(tvOS)
    private static let findMoreTitle = "查找更多来源"
    #else
    private static let findMoreTitle = "更多来源"
    #endif

    // MARK: Sources

    private var sourcePicker: some View {
        VStack(alignment: .leading, spacing: Layout.shelfVerticalPadding * 2) {
            HStack(spacing: Layout.shelfVerticalPadding * 2) {
                Text("来源（可播放 \(playableHits.count) / 共 \(hits.count)）").font(.title3.bold())
                if probes.count < hits.count {
                    ProgressView()
                    Text("正在检测…").font(.callout).foregroundStyle(.secondary)
                }
            }
            ScrollView(.horizontal) {
                HStack(spacing: Layout.shelfSpacing / 2) {
                    ForEach(listedHits) { hit in
                        Button {
                            userPicked = true
                            Task { await select(hit) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    if hit.id == selected?.id { Image(systemName: "checkmark.circle.fill") }
                                    Text(hit.sourceName).font(.callout.bold())
                                }
                                Text(probeStatus(hit)).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(minWidth: Layout.sourceMinWidth, alignment: .leading)
                        }
                        .touchButtonStyle()
                        .tint(hit.id == selected?.id ? .accentColor : nil)
                    }
                    if !unplayableHits.isEmpty {
                        Button {
                            showUnplayable.toggle()
                        } label: {
                            Text(showUnplayable ? "隐藏无法播放的来源" : "\(unplayableHits.count) 个来源无法播放，已隐藏")
                                .font(.callout)
                                .frame(minWidth: Layout.sourceMinWidth)
                        }
                        .touchButtonStyle()
                    }
                }
                .padding(.vertical, Layout.shelfVerticalPadding)
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
    }

    /// Verified-playable sources, highest resolution first, then fastest.
    private var playableHits: [SearchHit] {
        func tier(_ hit: SearchHit) -> Int {
            switch probes[hit.id]?.height ?? 0 {
            case 2000...: 4
            case 1000...: 3
            case 700...: 2
            default: 1
            }
        }
        return hits.filter { probes[$0.id]?.isPlayable == true }.sorted {
            let (a, b) = (tier($0), tier($1))
            return a != b ? a > b : (probes[$0.id]?.latency ?? 0) < (probes[$1.id]?.latency ?? 0)
        }
    }

    private var unplayableHits: [SearchHit] {
        hits.filter { probes[$0.id]?.isPlayable == false }
    }

    private var listedHits: [SearchHit] {
        playableHits + hits.filter { probes[$0.id] == nil } + (showUnplayable ? unplayableHits : [])
    }

    private func probeStatus(_ hit: SearchHit) -> String {
        guard let result = probes[hit.id] else { return "检测中…" }
        guard result.isPlayable else { return "无法播放" }
        let quality = result.height.map(VideoResolution.label) ?? "可播放"
        return [quality, String(format: "%.1f 秒", result.latency), hit.remarks].compactMap { $0 }.joined(separator: " · ")
    }

    /// Probes sources in parallel; as results arrive the top of the list becomes the default, unless the user picked one.
    /// If none of them can play, searches every source (paused ones too) for more and probes those.
    private func probe(_ list: [SearchHit]) async {
        let cms = app.cms
        let jobs = list.filter { probes[$0.id] == nil }.map { ($0, app.source(for: $0)) }
        await withTaskGroup(of: (String, ProbeResult).self) { group in
            for (hit, source) in jobs {
                group.addTask { (hit.id, await cms.probe(hit, source: source)) }
            }
            for await (id, result) in group {
                probes[id] = result
                if let detail = result.detail { detailCache[id] = detail }
                await selectBestPlayable()
            }
        }
        if playableHits.isEmpty, !hits.isEmpty, probes.count == hits.count, !searchedForMore {
            searchedForMore = true
            await findMoreSources()
        }
    }

    private func selectBestPlayable() async {
        guard !userPicked else { return }
        if let resumable = playableHits.first(where: { $0.id == record?.id }) {
            if selected?.id != resumable.id { await select(resumable) }
            return
        }
        if let best = playableHits.first, selected?.id != best.id { await select(best) }
    }

    // MARK: Episodes

    @ViewBuilder
    private var episodesSection: some View {
        if let episodes = detail?.episodes, episodes.count > 1 {
            VStack(alignment: .leading, spacing: Layout.shelfVerticalPadding * 2) {
                Text("选集（\(episodes.count)）").font(.title3.bold())
                EpisodeGrid(episodes: episodes, current: record?.episodeIndex, marks: episodeMarks) { index in
                    let resume = record?.episodeIndex == index ? record?.position ?? 0 : 0
                    play(index: index, resume: resume)
                }
            }
        }
    }

    // MARK: Actions

    private func select(_ hit: SearchHit) async {
        selected = hit
        loadError = nil
        if let cached = detailCache[hit.id] {
            detail = cached
            return
        }
        detail = nil
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await app.cms.detail(vodId: hit.vodId, source: app.source(for: hit))
            guard selected?.id == hit.id else { return }
            detailCache[hit.id] = result
            detail = result
        } catch {
            guard selected?.id == hit.id else { return }
            loadError = "\(hit.sourceName)：\(error.localizedDescription)" + (hits.count > 1 ? "，请换个来源" : "")
        }
    }

    private var episodeMarks: [Int: String] {
        #if os(iOS)
        downloadMarks
        #else
        [:]
        #endif
    }

    private func play(index: Int, resume: Double) {
        guard let selected, let episodes = detail?.episodes, episodes.indices.contains(index) else { return }
        #if os(iOS)
        // A downloaded episode plays from the phone: no data used, and it works offline.
        if let item = DownloadStore.shared.item(for: selected, episode: index), item.isDone {
            Task { app.nowPlaying = try? await DownloadStore.shared.playbackRequest(for: item, resumePosition: resume) }
            return
        }
        #endif
        app.nowPlaying = PlaybackRequest(
            hit: selected,
            title: title,
            episodes: episodes,
            startIndex: index,
            resumePosition: resume,
            alternatives: (listedHits + unplayableHits.filter { !listedHits.contains($0) }).filter { $0.id != selected.id }
        )
    }

    /// Searches all sources for the same title and merges matching hits into the picker.
    private func findMoreSources() async {
        isFindingSources = true
        defer { isFindingSources = false }
        let target = TitleMatching.normalize(request.title)
        let known = Set(hits.map(\.id))
        var found: [SearchHit] = []
        for await outcome in app.searchAll(request.title, includePaused: true) {
            let matches = outcome.hits.filter { TitleMatching.normalize($0.name) == target && !known.contains($0.id) }
            let existing = Set(hits.map(\.id))
            let fresh = matches.filter { !existing.contains($0.id) }
            hits.append(contentsOf: fresh)
            found += fresh
        }
        isFindingSources = false
        await probe(found)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "" }
        let total = Int(seconds)
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Episode buttons, the current one highlighted. Used on the detail page and under the iPhone player.
struct EpisodeGrid: View {
    let episodes: [Episode]
    let current: Int?
    /// Optional symbol per episode index, e.g. downloaded ones.
    var marks: [Int: String] = [:]
    let select: (Int) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.episodeMinWidth), spacing: Layout.shelfSpacing / 2)], spacing: Layout.shelfSpacing / 2) {
            ForEach(Array(episodes.enumerated()), id: \.offset) { index, episode in
                Button { select(index) } label: {
                    HStack(spacing: 4) {
                        Text(episode.name).lineLimit(1)
                        if let mark = marks[index] { Image(systemName: mark).font(.caption2) }
                    }
                    .frame(maxWidth: .infinity)
                    .fontWeight(index == current ? .bold : .regular)
                    // Hierarchical styles, not fixed colors: a focused tvOS button turns white and its text must go dark.
                    .foregroundStyle(index == current ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                }
                .touchButtonStyle()
            }
        }
    }
}
