import Foundation

/// Removes ad segment groups from HLS media playlists. A faithful port of LibreTV's `stripAdGroups` (`src/lib/m3u8.ts`):
/// whole DISCONTINUITY groups are dropped (not just the markers), because each group has its own PTS base.
public enum M3U8AdFilter {
    static let leadAdMaxSeconds = 90.0
    static let leadAdMaxSegments = 20
    static let interstitialMaxSeconds = 30.0
    static let interstitialNeighborMinSeconds = 120.0

    public static func stripAdGroups(_ content: String) -> String {
        guard !content.isEmpty else { return "" }
        return stripLeadingDiscontinuity(stripLeadAdGroup(stripInterstitialAdGroups(stripMarkedAdGroups(content))))
    }

    static func isDisc(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces) == "#EXT-X-DISCONTINUITY"
    }

    static func isSegment(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && !t.hasPrefix("#")
    }

    static func isKeyOrMap(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("#EXT-X-KEY") || t.hasPrefix("#EXT-X-MAP")
    }

    static func extinfSeconds(_ line: String) -> Double? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("#EXTINF:") else { return nil }
        let value = t.dropFirst("#EXTINF:".count).prefix { $0.isNumber || $0 == "." }
        return Double(value) ?? 0
    }

    static func lines(_ content: String) -> [String] {
        content.components(separatedBy: "\n")
    }

    /// Strips a short pre-roll group (dytt-style) when it is clearly distinct from the regular chunking.
    static func stripLeadAdGroup(_ content: String) -> String {
        let lines = lines(content)
        let discIdx = lines.indices.filter { isDisc(lines[$0]) }

        // Fixed-size chunking with a marker at every seam is not an ad: skip when the lead group looks like the rest.
        if discIdx.count >= 4 {
            func groupSize(_ from: Int, _ to: Int) -> Int {
                (from..<to).filter { isSegment(lines[$0]) }.count
            }
            let leadSize = groupSize(discIdx[0] + 1, discIdx[1])
            let others = (1..<discIdx.count).map { g in
                groupSize(discIdx[g] + 1, g + 1 < discIdx.count ? discIdx[g + 1] : lines.count)
            }.sorted()
            let median = others[others.count / 2]
            if Double(abs(leadSize - median)) <= max(3, Double(median) * 0.5) { return content }
        }

        guard let firstDisc = discIdx.first else { return content }
        if lines[..<firstDisc].contains(where: isSegment) { return content }
        guard let nextDisc = discIdx.dropFirst().first(where: { $0 > firstDisc }) else { return content }

        var seconds = 0.0
        var count = 0
        for i in (firstDisc + 1)..<nextDisc {
            if let s = extinfSeconds(lines[i]) {
                seconds += s
            } else if isSegment(lines[i]) {
                count += 1
            }
        }
        if count == 0 || count > leadAdMaxSegments { return content }
        if seconds <= 0 || seconds > leadAdMaxSeconds { return content }

        let kept = lines.enumerated().filter { i, line in
            i < firstDisc || i >= nextDisc || isKeyOrMap(line)
        }.map(\.element)
        var out: [String] = []
        var seenSegment = false
        for line in kept {
            if !seenSegment && isDisc(line) { continue }
            if isSegment(line) { seenSegment = true }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    private static let adURLPattern = try! NSRegularExpression(pattern: #"adjump|advert|/ads?/"#, options: [.caseInsensitive])

    static func looksLikeAdURL(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return adURLPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// Drops any group whose every segment URL looks like an ad (e.g. `/video/adjump/...`).
    static func stripMarkedAdGroups(_ content: String) -> String {
        let lines = lines(content)
        var drop = [Bool](repeating: false, count: lines.count)
        var i = 0
        while i < lines.count {
            guard isDisc(lines[i]) else {
                i += 1
                continue
            }
            var j = i + 1
            var count = 0
            var allAd = true
            while j < lines.count && !isDisc(lines[j]) {
                if isSegment(lines[j]) {
                    count += 1
                    if !looksLikeAdURL(lines[j]) { allAd = false }
                }
                j += 1
            }
            if count > 0 && allAd {
                drop[i] = true
                for k in (i + 1)..<j where !isKeyOrMap(lines[k]) { drop[k] = true }
            }
            i = j
        }
        guard drop.contains(true) else { return content }
        return lines.enumerated().filter { !drop[$0.offset] }.map(\.element).joined(separator: "\n")
    }

    struct Group {
        var start: Int
        var end: Int
        var discLine: Int
        var seconds: Double
        var count: Int
    }

    static func scanGroups(_ lines: [String]) -> [Group] {
        let discIdx = lines.indices.filter { isDisc(lines[$0]) }
        let bounds = [0] + discIdx + [lines.count]
        return (0..<(bounds.count - 1)).map { k in
            let start = k == 0 ? 0 : bounds[k] + 1
            let end = bounds[k + 1]
            var seconds = 0.0
            var count = 0
            for i in start..<max(start, end) {
                if let s = extinfSeconds(lines[i]) {
                    seconds += s
                } else if isSegment(lines[i]) {
                    count += 1
                }
            }
            return Group(start: start, end: end, discLine: k == 0 ? -1 : bounds[k], seconds: seconds, count: count)
        }
    }

    /// Drops a ≤30s group sandwiched between two ≥120s groups (duration-only mid-roll ads).
    static func stripInterstitialAdGroups(_ content: String) -> String {
        let lines = lines(content)
        let groups = scanGroups(lines)
        var drop = [Bool](repeating: false, count: lines.count)
        for k in groups.indices.dropFirst() {
            let g = groups[k]
            guard g.count > 0, g.discLine >= 0 else { continue }
            guard g.seconds > 0, g.seconds <= interstitialMaxSeconds else { continue }
            guard groups[k - 1].seconds >= interstitialNeighborMinSeconds else { continue }
            guard k + 1 < groups.count, groups[k + 1].seconds >= interstitialNeighborMinSeconds else { continue }
            drop[g.discLine] = true
            for i in g.start..<g.end where !isKeyOrMap(lines[i]) { drop[i] = true }
        }
        guard drop.contains(true) else { return content }
        return lines.enumerated().filter { !drop[$0.offset] }.map(\.element).joined(separator: "\n")
    }

    static func stripLeadingDiscontinuity(_ content: String) -> String {
        let lines = lines(content)
        guard let firstSegment = lines.firstIndex(where: isSegment), firstSegment > 0 else { return content }
        let kept = lines.enumerated().filter { !($0.offset < firstSegment && isDisc($0.element)) }.map(\.element)
        return kept.count == lines.count ? content : kept.joined(separator: "\n")
    }
}

/// Rewrites playlist URIs for playback through an `AVAssetResourceLoaderDelegate`:
/// nested playlists go through `wrapPlaylist` so they are filtered too; segments, keys and init maps become absolute URLs.
public enum M3U8Rewriter {
    public static func isMasterPlaylist(_ content: String) -> Bool {
        content.contains("#EXT-X-STREAM-INF")
    }

    public static func rewrite(_ content: String, baseURL: URL, wrapPlaylist: (URL) -> URL) -> String {
        let master = isMasterPlaylist(content)
        var nextLineIsPlaylist = false
        return M3U8AdFilter.lines(content).map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                nextLineIsPlaylist = trimmed.hasPrefix("#EXT-X-STREAM-INF")
                let playlistAttr = trimmed.hasPrefix("#EXT-X-MEDIA:") || trimmed.hasPrefix("#EXT-X-I-FRAME-STREAM-INF")
                let resourceAttr = trimmed.hasPrefix("#EXT-X-KEY") || trimmed.hasPrefix("#EXT-X-MAP") || trimmed.hasPrefix("#EXT-X-SESSION-KEY")
                guard playlistAttr || resourceAttr else { return line }
                return rewriteURIAttribute(line) { uri in
                    guard let absolute = URL(string: uri, relativeTo: baseURL)?.absoluteURL else { return uri }
                    return (playlistAttr ? wrapPlaylist(absolute) : absolute).absoluteString
                }
            }
            guard !trimmed.isEmpty, let absolute = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL else { return line }
            let isPlaylist = master && (nextLineIsPlaylist || absolute.path.lowercased().hasSuffix(".m3u8"))
            nextLineIsPlaylist = false
            return (isPlaylist ? wrapPlaylist(absolute) : absolute).absoluteString
        }.joined(separator: "\n")
    }

    static func rewriteURIAttribute(_ line: String, transform: (String) -> String) -> String {
        guard let start = line.range(of: "URI=\""),
              let end = line.range(of: "\"", range: start.upperBound..<line.endIndex) else { return line }
        let uri = String(line[start.upperBound..<end.lowerBound])
        return line.replacingCharacters(in: start.upperBound..<end.lowerBound, with: transform(uri))
    }
}

/// Maps `https://host/a.m3u8` ⇄ `ltv-https://host/a.m3u8` so AVFoundation hands playlist loads to our delegate.
public enum HLSProxyScheme {
    public static let prefix = "ltv-"

    public static func wrap(_ url: URL) -> URL {
        guard let scheme = url.scheme, !scheme.hasPrefix(prefix),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.scheme = prefix + scheme
        return components.url ?? url
    }

    public static func unwrap(_ url: URL) -> URL? {
        guard let scheme = url.scheme, scheme.hasPrefix(prefix),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = String(scheme.dropFirst(prefix.count))
        return components.url
    }
}
