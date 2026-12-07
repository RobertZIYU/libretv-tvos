import LibreTVCore
import SwiftUI

/// Poster, info, source picker and episode grid for one title. Switching source keeps the episode position.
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
    @State private var failedDetails: Set<String> = []

    private var title: String { detail?.title ?? selected?.name ?? request.title }
    private var record: WatchRecord? { app.watchRecord(forAnyOf: hits) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                header
                if hits.count > 1 { sourcePicker }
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
            .padding(.horizontal, 80)
            .padding(.vertical, 40)
        }
        .task {
            guard hits.isEmpty else { return }
            hits = app.ranked(request.hits)
            let preferred = record.flatMap { r in hits.first { $0.id == r.id } } ?? hits.first
            if let preferred { await select(preferred, autoAdvance: true) }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 60) {
            PosterImage(url: detail?.cover ?? selected?.pic ?? request.pic, title: title)
                .frame(width: 360)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 24) {
                Text(title).font(.title.bold()).lineLimit(2)
                Text(metaLine).foregroundStyle(.secondary)
                if let director = detail?.director { infoRow("导演", director) }
                if let actor = detail?.actor { infoRow("主演", actor) }
                actionButtons.padding(.top, 20)
                if let loadError {
                    Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        }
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
        HStack(spacing: 30) {
            if let episodes = detail?.episodes, !episodes.isEmpty {
                if let record, record.id == selected?.id, episodes.indices.contains(record.episodeIndex) {
                    Button {
                        play(index: record.episodeIndex, resume: record.position)
                    } label: {
                        Label("继续 \(record.episodeName) \(Self.clock(record.position))", systemImage: "play.fill")
                    }
                } else {
                    Button { play(index: 0, resume: 0) } label: {
                        Label(episodes.count > 1 ? "播放 \(episodes[0].name)" : "播放", systemImage: "play.fill")
                    }
                }
            } else if isLoading {
                ProgressView()
            }
            if let selected {
                Button {
                    app.toggleFavorite(selected)
                } label: {
                    Label(app.isFavorite(selected) ? "已收藏" : "收藏", systemImage: app.isFavorite(selected) ? "heart.fill" : "heart")
                }
            }
            Button {
                Task { await findMoreSources() }
            } label: {
                if isFindingSources {
                    ProgressView()
                } else {
                    Label("查找更多来源", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(isFindingSources)
        }
    }

    // MARK: Sources

    private var sourcePicker: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("来源（\(hits.count)）").font(.title3.bold())
            ScrollView(.horizontal) {
                HStack(spacing: 24) {
                    ForEach(hits) { hit in
                        Button {
                            Task { await select(hit) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    if hit.id == selected?.id { Image(systemName: "checkmark.circle.fill") }
                                    Text(hit.sourceName).font(.callout.bold())
                                }
                                Text(hit.remarks ?? hit.year ?? " ").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(minWidth: 220, alignment: .leading)
                        }
                    }
                }
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
        }
    }

    // MARK: Episodes

    @ViewBuilder
    private var episodesSection: some View {
        if let episodes = detail?.episodes, episodes.count > 1 {
            VStack(alignment: .leading, spacing: 20) {
                Text("选集（\(episodes.count)）").font(.title3.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 24)], spacing: 24) {
                    ForEach(Array(episodes.enumerated()), id: \.offset) { index, episode in
                        Button {
                            let resume = (record?.id == selected?.id && record?.episodeIndex == index) ? record?.position ?? 0 : 0
                            play(index: index, resume: resume)
                        } label: {
                            Text(episode.name)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .fontWeight(isCurrent(index) ? .bold : .regular)
                                .foregroundStyle(isCurrent(index) ? Color.accentColor : .primary)
                        }
                    }
                }
            }
        }
    }

    private func isCurrent(_ index: Int) -> Bool {
        record?.id == selected?.id && record?.episodeIndex == index
    }

    // MARK: Actions

    /// With `autoAdvance`, a source whose details fail to load is skipped for the next one, searching more if all fail.
    private func select(_ hit: SearchHit, autoAdvance: Bool = false) async {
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
            failedDetails.insert(hit.id)
            if autoAdvance {
                if let next = hits.first(where: { !failedDetails.contains($0.id) }) {
                    await select(next, autoAdvance: true)
                    return
                }
                if !isFindingSources {
                    await findMoreSources()
                    if let next = hits.first(where: { !failedDetails.contains($0.id) }) {
                        await select(next, autoAdvance: true)
                        return
                    }
                }
            }
            loadError = "\(hit.sourceName)：\(error.localizedDescription)" + (hits.count > 1 ? "，请换个来源" : "")
        }
    }

    private func play(index: Int, resume: Double) {
        guard let selected, let episodes = detail?.episodes, episodes.indices.contains(index) else { return }
        app.nowPlaying = PlaybackRequest(
            hit: selected,
            title: title,
            episodes: episodes,
            startIndex: index,
            resumePosition: resume,
            alternatives: hits.filter { $0.id != selected.id }
        )
    }

    /// Searches all sources for the same title and merges matching hits into the picker.
    private func findMoreSources() async {
        isFindingSources = true
        defer { isFindingSources = false }
        let target = TitleMatching.normalize(request.title)
        let known = Set(hits.map(\.id))
        for await outcome in app.searchAll(request.title, includePaused: true) {
            let matches = outcome.hits.filter { TitleMatching.normalize($0.name) == target && !known.contains($0.id) }
            let existing = Set(hits.map(\.id))
            hits.append(contentsOf: matches.filter { !existing.contains($0.id) })
        }
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "" }
        let total = Int(seconds)
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
