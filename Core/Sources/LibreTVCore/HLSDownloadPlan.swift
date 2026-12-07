import Foundation

/// What to fetch to keep an HLS episode offline, and the playlist that plays it from local files.
/// Every segment, key and init map gets a local file name; the playlist refers to those names.
public struct HLSDownloadPlan: Codable, Equatable, Sendable {
    public struct Resource: Codable, Hashable, Sendable {
        public var file: String
        public var url: String

        public init(file: String, url: String) {
            self.file = file
            self.url = url
        }
    }

    public var playlist: String
    public var resources: [Resource]

    /// The highest-bandwidth variant of a master playlist.
    public static func bestVariant(masterPlaylist: String, baseURL: URL) -> URL? {
        var best: (bandwidth: Int, url: URL)?
        var pendingBandwidth: Int?
        for raw in masterPlaylist.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                pendingBandwidth = attribute("BANDWIDTH", in: line).flatMap(Int.init) ?? 0
            } else if let bandwidth = pendingBandwidth, !line.isEmpty, !line.hasPrefix("#") {
                pendingBandwidth = nil
                if let url = URL(string: line, relativeTo: baseURL)?.absoluteURL, bandwidth >= (best?.bandwidth ?? -1) {
                    best = (bandwidth, url)
                }
            }
        }
        return best?.url
    }

    /// `content` is a media playlist (ads already stripped if wanted); `baseURL` resolves relative URIs.
    public init(mediaPlaylist content: String, baseURL: URL) {
        var resources: [Resource] = []
        var fileForURL: [String: String] = [:]
        var segments = 0, keys = 0, maps = 0

        func local(_ uri: String, kind: String) -> String? {
            guard let url = URL(string: uri, relativeTo: baseURL)?.absoluteString else { return nil }
            if let existing = fileForURL[url] { return existing }
            let file: String
            switch kind {
            case "key":
                keys += 1
                file = "key\(keys).bin"
            case "map":
                maps += 1
                file = "map\(maps).mp4"
            default:
                segments += 1
                file = String(format: "s%05d.ts", segments)
            }
            fileForURL[url] = file
            resources.append(Resource(file: file, url: url))
            return file
        }

        var out: [String] = []
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-KEY") || line.hasPrefix("#EXT-X-MAP") {
                let kind = line.hasPrefix("#EXT-X-KEY") ? "key" : "map"
                if let uri = Self.attribute("URI", in: line), let file = local(uri, kind: kind) {
                    out.append(line.replacingOccurrences(of: "URI=\"\(uri)\"", with: "URI=\"\(file)\""))
                } else {
                    out.append(line)
                }
            } else if line.isEmpty || line.hasPrefix("#") {
                out.append(line)
            } else if let file = local(line, kind: "segment") {
                out.append(file)
            }
        }
        playlist = out.joined(separator: "\n")
        self.resources = resources
    }

    /// Reads `NAME=value` or `NAME="value"` from a tag's attribute list.
    static func attribute(_ name: String, in line: String) -> String? {
        var search = line.startIndex..<line.endIndex
        var found: Range<String.Index>?
        while let range = line.range(of: "\(name)=", range: search) {
            // Must start an attribute, so BANDWIDTH doesn't match inside AVERAGE-BANDWIDTH.
            if range.lowerBound > line.startIndex, [":", ","].contains(line[line.index(before: range.lowerBound)]) {
                found = range
                break
            }
            search = range.upperBound..<line.endIndex
        }
        guard let range = found else { return nil }
        let rest = line[range.upperBound...]
        if rest.hasPrefix("\"") {
            return rest.dropFirst().split(separator: "\"", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
        }
        return rest.split(separator: ",", maxSplits: 1).first.map { String($0) }
    }
}
