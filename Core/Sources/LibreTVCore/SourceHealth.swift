import Foundation

/// One source's track record. Consecutive search failures pause it with a growing backoff (any success
/// clears that), and recency-weighted playback results rank it against other sources for the same title.
public struct SourceHealth: Codable, Hashable, Sendable {
    public private(set) var searchFailures = 0
    public private(set) var pausedUntil: Date?
    public private(set) var plays = 0.0
    public private(set) var playFailures = 0.0

    static let pauseThreshold = 3
    static let basePause: TimeInterval = 30 * 60
    static let maxPause: TimeInterval = 24 * 3600
    /// Weight kept by older playback results on each new one, so a source that broke recently sinks fast.
    static let decay = 0.8

    public init() {}

    public func isPaused(at now: Date = Date()) -> Bool {
        pausedUntil.map { $0 > now } ?? false
    }

    public mutating func recordSearch(succeeded: Bool, at now: Date = Date()) {
        guard !succeeded else {
            searchFailures = 0
            pausedUntil = nil
            return
        }
        searchFailures += 1
        guard searchFailures >= Self.pauseThreshold else { return }
        let doublings = Double(searchFailures - Self.pauseThreshold)
        pausedUntil = now.addingTimeInterval(min(Self.maxPause, Self.basePause * pow(2, doublings)))
    }

    public mutating func recordPlayback(succeeded: Bool) {
        plays = plays * Self.decay + (succeeded ? 1 : 0)
        playFailures = playFailures * Self.decay + (succeeded ? 0 : 1)
    }

    /// Smoothed playback success rate; 0.5 for a source never played.
    public var score: Double {
        (plays + 1) / (plays + playFailures + 2)
    }

    public mutating func resume() {
        searchFailures = 0
        pausedUntil = nil
    }
}

public enum SourceRanking {
    /// Best-scoring sources first; ties keep their original order.
    public static func rank(_ hits: [SearchHit], health: [String: SourceHealth]) -> [SearchHit] {
        hits.enumerated().sorted { a, b in
            let (sa, sb) = (health[a.element.sourceURL]?.score ?? 0.5, health[b.element.sourceURL]?.score ?? 0.5)
            return sa != sb ? sa > sb : a.offset < b.offset
        }.map(\.element)
    }
}
