import Foundation
import LibreTVCore
import Observation

/// Streams a multi-source search: groups update as each source answers.
@MainActor
@Observable
final class SearchModel {
    private(set) var query = ""
    private(set) var groups: [SearchGroup] = []
    private(set) var isSearching = false
    private(set) var finishedSources = 0
    private(set) var totalSources = 0
    private(set) var failures: [String] = []

    private var hits: [SearchHit] = []
    private var task: Task<Void, Never>?

    func search(_ text: String, app: AppModel) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != query || groups.isEmpty else { return }
        task?.cancel()
        query = trimmed
        hits = []
        groups = []
        failures = []
        finishedSources = 0
        guard !trimmed.isEmpty else {
            isSearching = false
            return
        }
        let sources = app.enabledSources
        totalSources = sources.count
        isSearching = !sources.isEmpty
        let stream = app.cms.searchAll(trimmed, sources: sources, filterAdult: app.settings.filterAdult)
        task = Task { [weak self] in
            for await outcome in stream {
                guard let self, !Task.isCancelled else { return }
                self.finishedSources += 1
                if let error = outcome.error {
                    self.failures.append("\(outcome.source.name)：\(error)")
                }
                self.hits.append(contentsOf: outcome.hits)
                self.groups = SearchAggregation.group(self.hits, query: trimmed)
            }
            guard let self, !Task.isCancelled else { return }
            self.isSearching = false
            if !self.groups.isEmpty { app.rememberSearch(trimmed) }
        }
    }

    func cancel() {
        task?.cancel()
        isSearching = false
    }
}
