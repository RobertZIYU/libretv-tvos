import Foundation

/// One source's search record: consecutive failures pause it with a growing backoff; any success clears that.
public struct SourceHealth: Codable, Hashable, Sendable {
    public private(set) var searchFailures = 0
    public private(set) var pausedUntil: Date?

    static let pauseThreshold = 3
    static let basePause: TimeInterval = 30 * 60
    static let maxPause: TimeInterval = 24 * 3600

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

    public mutating func resume() {
        searchFailures = 0
        pausedUntil = nil
    }
}
