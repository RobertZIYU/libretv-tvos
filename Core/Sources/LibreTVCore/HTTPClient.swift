import Foundation

public enum LibreTVError: Error, LocalizedError, Sendable, Equatable {
    case httpStatus(Int)
    case invalidURL(String)
    case invalidResponse(String)
    case timedOut
    case noPlayableEpisodes

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code): "HTTP \(code)"
        case .invalidURL(let url): "无效的地址：\(url)"
        case .invalidResponse(let reason): reason
        case .timedOut: "请求超时"
        case .noPlayableEpisodes: "未找到播放资源"
        }
    }
}

public struct HTTPClient: Sendable {
    public static let browserUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(
        from url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 8
    ) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LibreTVError.httpStatus(http.statusCode)
        }
        return data
    }

    public func json(
        from url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 8
    ) async throws -> Any {
        let data = try await data(from: url, headers: headers, timeout: timeout)
        return try JSONLoose.parse(data)
    }

    public func text(from url: URL, headers: [String: String] = [:], timeout: TimeInterval = 8) async throws -> String {
        let data = try await data(from: url, headers: headers, timeout: timeout)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Runs `operation`, throwing `LibreTVError.timedOut` if it does not finish within `seconds`.
public func withDeadline<T: Sendable>(
    seconds: TimeInterval,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw LibreTVError.timedOut
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw LibreTVError.timedOut }
        return first
    }
}

/// JSON parsing that tolerates a BOM, `//` and `/* */` comments, and trailing commas (common in shared TVBox configs).
public enum JSONLoose {
    public static func parse(_ data: Data) throws -> Any {
        if let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return value
        }
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let cleaned = stripTrailingCommas(stripComments(text))
        do {
            return try JSONSerialization.jsonObject(with: Data(cleaned.utf8), options: [.fragmentsAllowed])
        } catch {
            throw LibreTVError.invalidResponse("返回内容不是有效的 JSON")
        }
    }

    static func stripComments(_ text: String) -> String {
        let chars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        var inString = false
        while i < chars.count {
            let ch = chars[i]
            let next: Unicode.Scalar? = i + 1 < chars.count ? chars[i + 1] : nil
            if inString {
                out.append(ch)
                if ch == "\\", let next {
                    out.append(next)
                    i += 2
                    continue
                }
                if ch == "\"" { inString = false }
                i += 1
                continue
            }
            if ch == "\"" {
                inString = true
                out.append(ch)
                i += 1
                continue
            }
            if ch == "/", next == "/" {
                while i < chars.count, chars[i] != "\n" { i += 1 }
                continue
            }
            if ch == "/", next == "*" {
                i += 2
                while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 2
                continue
            }
            out.append(ch)
            i += 1
        }
        return String(out)
    }

    static func stripTrailingCommas(_ text: String) -> String {
        let chars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var inString = false
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inString {
                out.append(ch)
                if ch == "\\", i + 1 < chars.count {
                    out.append(chars[i + 1])
                    i += 2
                    continue
                }
                if ch == "\"" { inString = false }
                i += 1
                continue
            }
            if ch == "\"" { inString = true }
            if ch == "," {
                var j = i + 1
                while j < chars.count, chars[j].properties.isWhitespace { j += 1 }
                if j < chars.count, chars[j] == "}" || chars[j] == "]" {
                    i += 1
                    continue
                }
            }
            out.append(ch)
            i += 1
        }
        return String(out)
    }
}
