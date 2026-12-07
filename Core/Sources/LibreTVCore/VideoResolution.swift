import Foundation

/// Finds a stream's vertical resolution the way LibreTV's quality probe does: from the master playlist's
/// RESOLUTION (or BANDWIDTH) when there is one, else from the H.264 SPS in the first video segment.
public enum VideoResolution {
    /// "4K", "1080P", "720P"… for display.
    public static func label(_ height: Int) -> String {
        switch height {
        case 2000...: "4K"
        case 1000...: "1080P"
        case 700...: "720P"
        case 460...: "480P"
        default: "\(height)P"
        }
    }

    /// Highest variant in a master playlist.
    public static func height(fromMasterPlaylist text: String) -> Int? {
        var best: Int?
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("#EXT-X-STREAM-INF") {
            var height: Int?
            if let r = line.range(of: #"RESOLUTION=(\d+)x(\d+)"#, options: .regularExpression) {
                let dims = line[r].dropFirst("RESOLUTION=".count).split(separator: "x").compactMap { Int($0) }
                height = dims.min()
            } else if let r = line.range(of: #"BANDWIDTH=(\d+)"#, options: .regularExpression),
                      let bandwidth = Int(line[r].dropFirst("BANDWIDTH=".count)) {
                height = [(20_000_000, 4320), (10_000_000, 2160), (5_000_000, 1080), (3_000_000, 720), (1_500_000, 540), (800_000, 480), (400_000, 360)]
                    .first { bandwidth >= $0.0 }?.1 ?? 240
            }
            if let height, height > (best ?? 0) { best = height }
        }
        return best
    }

    /// Reads the first H.264 SPS out of MPEG-TS bytes (the start of a segment is enough).
    public static func height(fromTransportStream data: Data) -> Int? {
        let bytes = [UInt8](data)
        var streams: [Int: [UInt8]] = [:]
        var offset = bytes.firstIndex(of: 0x47) ?? 0
        while offset + 188 <= bytes.count {
            defer { offset += 188 }
            guard bytes[offset] == 0x47 else { continue }
            let pid = (Int(bytes[offset + 1] & 0x1F) << 8) | Int(bytes[offset + 2])
            let adaptation = (bytes[offset + 3] >> 4) & 0x3
            var start = offset + 4
            if adaptation == 2 { continue }
            if adaptation == 3 { start += 1 + Int(bytes[offset + 4]) }
            guard start < offset + 188 else { continue }
            streams[pid, default: []].append(contentsOf: bytes[start..<(offset + 188)])
        }
        for stream in streams.values {
            if let sps = firstSPS(in: stream), let (width, height) = dimensions(fromSPS: sps) {
                return min(width, height)
            }
        }
        return nil
    }

    /// The SPS NAL unit (header byte included) after an Annex B start code, emulation-prevention bytes removed.
    static func firstSPS(in stream: [UInt8]) -> [UInt8]? {
        var i = 0
        while i + 4 < stream.count {
            guard stream[i] == 0, stream[i + 1] == 0, stream[i + 2] == 1 else { i += 1; continue }
            let header = stream[i + 3]
            guard header & 0x80 == 0, header & 0x1F == 7 else { i += 3; continue }
            var nal: [UInt8] = []
            var zeros = 0
            var j = i + 3
            while j < stream.count {
                let b = stream[j]
                if zeros >= 2 && b == 1 { break }  // next start code
                if zeros >= 2 && b == 3 { zeros = 0; j += 1; continue }
                zeros = b == 0 ? zeros + 1 : 0
                nal.append(b)
                j += 1
            }
            return nal
        }
        return nil
    }

    static func dimensions(fromSPS nal: [UInt8]) -> (Int, Int)? {
        guard nal.count > 4 else { return nil }
        var r = BitReader(Array(nal.dropFirst()))
        guard let profile = r.bits(8), r.bits(16) != nil, r.ue() != nil else { return nil }
        var chroma = 1
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile) {
            guard let c = r.ue() else { return nil }
            chroma = c
            if chroma == 3 { _ = r.bits(1) }
            guard r.ue() != nil, r.ue() != nil, r.bits(1) != nil, let scaling = r.bits(1) else { return nil }
            if scaling == 1 {
                for list in 0..<(chroma == 3 ? 12 : 8) {
                    guard let present = r.bits(1) else { return nil }
                    guard present == 1 else { continue }
                    var last = 8, next = 8
                    for _ in 0..<(list < 6 ? 16 : 64) where next != 0 {
                        guard let delta = r.se() else { return nil }
                        next = (last + delta + 256) % 256
                        if next != 0 { last = next }
                    }
                }
            }
        }
        guard r.ue() != nil, let pocType = r.ue() else { return nil }
        if pocType == 0 {
            guard r.ue() != nil else { return nil }
        } else if pocType == 1 {
            guard r.bits(1) != nil, r.se() != nil, r.se() != nil, let cycle = r.ue() else { return nil }
            for _ in 0..<cycle { guard r.se() != nil else { return nil } }
        }
        guard r.ue() != nil, r.bits(1) != nil, let widthMbs = r.ue(), let heightUnits = r.ue(), let frameMbsOnly = r.bits(1) else { return nil }
        if frameMbsOnly == 0 { _ = r.bits(1) }
        guard r.bits(1) != nil, let cropping = r.bits(1) else { return nil }
        var (left, right, top, bottom) = (0, 0, 0, 0)
        if cropping == 1 {
            guard let l = r.ue(), let rt = r.ue(), let t = r.ue(), let b = r.ue() else { return nil }
            (left, right, top, bottom) = (l, rt, t, b)
        }
        let fieldFactor = 2 - frameMbsOnly
        let (cropX, cropY) = switch chroma {
        case 1: (2, 2 * fieldFactor)
        case 2: (2, fieldFactor)
        default: (1, fieldFactor)
        }
        let width = (widthMbs + 1) * 16 - cropX * (left + right)
        let height = fieldFactor * (heightUnits + 1) * 16 - cropY * (top + bottom)
        return width > 0 && height > 0 ? (width, height) : nil
    }
}

private struct BitReader {
    private let bytes: [UInt8]
    private var position = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func bits(_ count: Int) -> Int? {
        guard position + count <= bytes.count * 8 else { return nil }
        var value = 0
        for _ in 0..<count {
            let bit = (bytes[position / 8] >> (7 - UInt8(position % 8))) & 1
            value = (value << 1) | Int(bit)
            position += 1
        }
        return value
    }

    /// Unsigned Exp-Golomb.
    mutating func ue() -> Int? {
        var zeros = 0
        while true {
            guard let bit = bits(1) else { return nil }
            if bit == 1 { break }
            zeros += 1
            guard zeros < 32 else { return nil }
        }
        guard let rest = bits(zeros) else { return nil }
        return (1 << zeros) - 1 + rest
    }

    /// Signed Exp-Golomb.
    mutating func se() -> Int? {
        guard let k = ue() else { return nil }
        return k % 2 == 1 ? (k + 1) / 2 : -(k / 2)
    }
}
