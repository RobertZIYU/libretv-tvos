import CommonCrypto
import Foundation

/// Whether a search hit can actually be played from here right now, and how fast it answered.
public struct ProbeResult: Sendable {
    public var detail: VideoDetail?
    public var isPlayable: Bool
    public var latency: TimeInterval
    /// Vertical resolution (1080 for 1080P), when it could be read.
    public var height: Int?
}

extension CMSClient {
    /// Loads the hit's details, then its first episode's playlist and first video segment: the same chain the player needs.
    /// Latency covers everything up to the first segment bytes.
    public func probe(_ hit: SearchHit, source: VodSource, timeout: TimeInterval = 10) async -> ProbeResult {
        let start = Date()
        var detail: VideoDetail?
        do {
            let loaded = try await withDeadline(seconds: timeout) { try await self.detail(vodId: hit.vodId, source: source) }
            detail = loaded
            let episodes = loaded.episodes
            guard let first = episodes.first, let url = URL(string: first.url) else { throw LibreTVError.noPlayableEpisodes }
            // Resolution comes from a middle episode like LibreTV's probe does: first episodes are often lower quality.
            let sample = episodes.count > 2 ? URL(string: episodes[episodes.count / 2].url) : nil
            let remaining = max(2, timeout - Date().timeIntervalSince(start))
            let (firstHeight, latency, sampledHeight) = try await withDeadline(seconds: remaining) {
                async let sampled: Int? = self.sampledHeight(of: sample)
                let firstHeight = try await self.firstSegmentHeight(of: url)
                let latency = Date().timeIntervalSince(start)
                return (firstHeight, latency, await sampled)
            }
            return ProbeResult(detail: loaded, isPlayable: true, latency: latency, height: sampledHeight ?? firstHeight)
        } catch {
            return ProbeResult(detail: detail, isPlayable: false, latency: Date().timeIntervalSince(start))
        }
    }

    private func sampledHeight(of url: URL?) async -> Int? {
        guard let url else { return nil }
        return (try? await firstSegmentHeight(of: url)) ?? nil
    }

    /// Fetches the start of the first segment (throwing if it can't be reached) and returns the resolution if readable.
    func firstSegmentHeight(of url: URL) async throws -> Int? {
        let firstBytes = ["Range": "bytes=0-65535"]
        guard url.path.lowercased().hasSuffix(".m3u8") else {
            _ = try await http.data(from: url, headers: ["Range": "bytes=0-1023"])
            return nil
        }
        var playlistURL = url
        var text = try await http.text(from: playlistURL)
        var height: Int?
        if M3U8Rewriter.isMasterPlaylist(text) {
            height = VideoResolution.height(fromMasterPlaylist: text)
            let absolute = M3U8Rewriter.rewrite(text, baseURL: playlistURL, wrapPlaylist: { $0 })
            guard let variant = Self.firstURI(in: absolute) else { throw LibreTVError.noPlayableEpisodes }
            playlistURL = variant
            text = try await http.text(from: playlistURL)
        }
        let media = M3U8Rewriter.rewrite(M3U8AdFilter.stripAdGroups(text), baseURL: playlistURL, wrapPlaylist: { $0 })
        guard let segment = Self.firstURI(in: media) else { throw LibreTVError.noPlayableEpisodes }
        var data = try await http.data(from: segment, headers: firstBytes)
        if height == nil, let key = Self.aesKey(in: text, playlistURL: playlistURL) {
            guard let keyData = try? await http.data(from: key.url), keyData.count == 16 else { return nil }
            data = Self.decryptAES128CBC(data, key: keyData, iv: key.iv)
        }
        return height ?? VideoResolution.height(fromTransportStream: data)
    }

    /// The AES-128 key of a media playlist; the IV defaults to the first segment's sequence number (RFC 8216 §5.2).
    static func aesKey(in playlist: String, playlistURL: URL) -> (url: URL, iv: Data)? {
        let lines = playlist.split(whereSeparator: \.isNewline).map(String.init)
        guard let line = lines.first(where: { $0.hasPrefix("#EXT-X-KEY") && $0.contains("METHOD=AES-128") }),
              let uriRange = line.range(of: #"URI="[^"]+""#, options: .regularExpression),
              let url = URL(string: String(line[uriRange].dropFirst(5).dropLast()), relativeTo: playlistURL)?.absoluteURL else { return nil }
        var iv = Data(count: 16)
        if let ivRange = line.range(of: #"IV=0[xX][0-9a-fA-F]{32}"#, options: .regularExpression) {
            let hex = Array(line[ivRange].dropFirst(5))
            iv = Data(stride(from: 0, to: 32, by: 2).compactMap { UInt8(String(hex[$0..<$0 + 2]), radix: 16) })
        } else if let sequence = lines.first(where: { $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") }).flatMap({ UInt64($0.dropFirst(22)) }) {
            withUnsafeBytes(of: sequence.bigEndian) { iv.replaceSubrange(8..<16, with: $0) }
        }
        return (url, iv)
    }

    /// Decrypts as many whole blocks as `data` holds; CBC lets a prefix of the segment be decrypted alone.
    static func decryptAES128CBC(_ data: Data, key: Data, iv: Data) -> Data {
        let input = data.prefix(data.count / 16 * 16)
        var output = Data(count: input.count)
        var written = 0
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0,
                                keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                                inBytes.baseAddress, input.count, out.baseAddress, input.count, &written)
                    }
                }
            }
        }
        return status == kCCSuccess ? output.prefix(written) : Data()
    }

    private static func firstURI(in playlist: String) -> URL? {
        playlist.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
            .flatMap(URL.init(string:))
    }
}
