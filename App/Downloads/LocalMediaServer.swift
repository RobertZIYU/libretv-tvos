#if os(iOS)
import Foundation
import Network

/// Serves downloaded episodes to AVPlayer at http://127.0.0.1:<port>/<folder>/<file>.
/// AVPlayer won't play HLS from file URLs, so offline playback goes through this loopback-only server.
final class LocalMediaServer: @unchecked Sendable {
    static let shared = LocalMediaServer()

    private let queue = DispatchQueue(label: "libretv.local-media-server")
    private var listener: NWListener?
    private var port: UInt16?
    private var waiters: [CheckedContinuation<URL, Error>] = []

    /// Starts listening if needed and returns the server's base URL.
    func baseURL() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let port = self.port, self.listener?.state == .ready {
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(port)")!)
                    return
                }
                self.waiters.append(continuation)
                if self.listener == nil { self.startListener() }
            }
        }
    }

    private func startListener() {
        do {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.stateUpdateHandler = { [weak self] state in self?.listenerChanged(state) }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            finishWaiters(.failure(error))
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            port = listener?.port?.rawValue
            if let port { finishWaiters(.success(URL(string: "http://127.0.0.1:\(port)")!)) }
        case .failed(let error):
            // Sockets can die while the app is suspended; the next request starts a fresh listener.
            listener?.cancel()
            listener = nil
            port = nil
            finishWaiters(.failure(error))
        case .cancelled:
            listener = nil
            port = nil
        default:
            break
        }
    }

    private func finishWaiters(_ result: Result<URL, Error>) {
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume(with: result) }
    }

    // MARK: Requests

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        readRequest(connection, buffer: Data())
    }

    private func readRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(connection, header: String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if error != nil || isComplete || buffer.count > 64 * 1024 {
                connection.cancel()
            } else {
                self.readRequest(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, header: String) {
        let lines = header.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD", let file = Self.file(forPath: String(parts[1])),
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value else {
            send(connection, status: "404 Not Found", headers: [:], body: nil)
            return
        }
        var range: ClosedRange<Int64> = 0...max(0, size - 1)
        var status = "200 OK"
        if let rangeLine = lines.first(where: { $0.lowercased().hasPrefix("range:") }),
           let requested = Self.byteRange(rangeLine, size: size) {
            range = requested
            status = "206 Partial Content"
        }
        var headers = [
            "Content-Type": Self.contentType(file.pathExtension),
            "Content-Length": "\(size == 0 ? 0 : range.count)",
            "Accept-Ranges": "bytes",
        ]
        if status.hasPrefix("206") { headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(size)" }
        let handle = parts[0] == "GET" && size > 0 ? try? FileHandle(forReadingFrom: file) : nil
        try? handle?.seek(toOffset: UInt64(range.lowerBound))
        send(connection, status: status, headers: headers, body: handle.map { ($0, Int64(range.count)) })
    }

    private func send(_ connection: NWConnection, status: String, headers: [String: String], body: (FileHandle, Int64)?) {
        var head = "HTTP/1.1 \(status)\r\nConnection: close\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        if headers["Content-Length"] == nil { head += "Content-Length: 0\r\n" }
        head += "\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            guard error == nil, let body else {
                connection.cancel()
                return
            }
            self?.sendChunks(connection, handle: body.0, remaining: body.1)
        })
    }

    /// Streams the file in 1 MB pieces so a whole movie is never held in memory.
    private func sendChunks(_ connection: NWConnection, handle: FileHandle, remaining: Int64) {
        guard remaining > 0, let chunk = try? handle.read(upToCount: Int(min(remaining, 1 << 20))), !chunk.isEmpty else {
            try? handle.close()
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard error == nil else {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.sendChunks(connection, handle: handle, remaining: remaining - Int64(chunk.count))
        })
    }

    /// Maps "/<folder>/<file>" inside the downloads directory; anything else (or any "..") is refused.
    static func file(forPath path: String) -> URL? {
        let clean = (path.split(separator: "?").first.map(String.init) ?? path).removingPercentEncoding ?? path
        let components = clean.split(separator: "/").map(String.init)
        guard components.count == 2, !components.contains(where: { $0.hasPrefix(".") || $0.contains("\\") }) else { return nil }
        return DownloadStore.directory.appendingPathComponent(components[0]).appendingPathComponent(components[1])
    }

    static func byteRange(_ line: String, size: Int64) -> ClosedRange<Int64>? {
        guard let spec = line.split(separator: "=", maxSplits: 1).last, size > 0 else { return nil }
        let bounds = spec.trimmingCharacters(in: .whitespaces).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }
        if bounds[0].isEmpty, let suffix = Int64(bounds[1]) { return max(0, size - suffix)...(size - 1) }
        guard let start = Int64(bounds[0]), start < size else { return nil }
        let end = Int64(bounds[1]).map { min($0, size - 1) } ?? size - 1
        return start <= end ? start...end : nil
    }

    static func contentType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "m3u8": "application/vnd.apple.mpegurl"
        case "ts": "video/mp2t"
        case "mp4": "video/mp4"
        default: "application/octet-stream"
        }
    }
}
#endif
