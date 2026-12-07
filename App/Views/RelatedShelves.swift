import LibreTVCore
import SwiftUI

/// 系列 (other seasons found in the user's sources) and 同类影片 (Douban recommendations) under a detail page.
/// Each shelf is hidden unless it has something to show.
struct RelatedShelves: View {
    @Environment(AppModel.self) private var app
    let title: String
    let year: String?

    @State private var series: [SearchGroup] = []
    @State private var similar: [DoubanItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 50) {
            if !series.isEmpty {
                PosterShelf(title: "系列（\(series.count)）", inset: 0) {
                    ForEach(series) { group in
                        PosterLink(
                            route: .detail(group.detailRequest),
                            title: group.title,
                            pic: group.pic,
                            subtitle: [group.year, group.remarks].compactMap { $0 }.joined(separator: " · "),
                            badge: group.hits.count > 1 ? "\(group.hits.count) 个来源" : nil
                        )
                        .frame(width: 240)
                    }
                }
            }
            if !similar.isEmpty {
                PosterShelf(title: "同类影片", inset: 0) {
                    ForEach(similar) { DoubanCard(item: $0).frame(width: 240) }
                }
            }
        }
        .task(id: title) {
            async let seriesResult = loadSeries()
            async let similarResult = (try? app.douban.similar(toTitle: title, year: year)) ?? []
            series = await seriesResult
            similar = await similarResult
        }
    }

    private func loadSeries() async -> [SearchGroup] {
        let base = TitleMatching.seriesBase(title)
        var hits: [SearchHit] = []
        for await outcome in app.cms.searchAll(base, sources: app.enabledSources, filterAdult: app.settings.filterAdult) {
            hits += outcome.hits
        }
        return SearchAggregation.seriesEntries(SearchAggregation.group(hits, query: base), currentTitle: title)
    }
}
