import Foundation

/// One history or favorite entry as the sync server stores it, shared with the desktop app.
/// Keyed by `TitleMatching.normalize(title)`; `updatedAt` is milliseconds since 1970; `deleted` marks a removal.
public struct SyncEntry: Codable, Hashable, Sendable {
    public var title: String?
    public var year: String?
    public var pic: String?
    public var typeName: String?
    public var sourceName: String?
    public var sourceURL: String?
    public var sourceKey: String?
    public var vodId: String?
    public var episodeIndex: Int?
    public var episodeName: String?
    public var episodeCount: Int?
    public var position: Double?
    public var duration: Double?
    public var updatedAt: Double
    public var deleted: Bool?

    public init(
        title: String? = nil, year: String? = nil, pic: String? = nil, typeName: String? = nil,
        sourceName: String? = nil, sourceURL: String? = nil, vodId: String? = nil,
        episodeIndex: Int? = nil, episodeName: String? = nil, episodeCount: Int? = nil,
        position: Double? = nil, duration: Double? = nil, updatedAt: Double, deleted: Bool? = nil
    ) {
        self.title = title
        self.year = year
        self.pic = pic
        self.typeName = typeName
        self.sourceName = sourceName
        self.sourceURL = sourceURL
        self.vodId = vodId
        self.episodeIndex = episodeIndex
        self.episodeName = episodeName
        self.episodeCount = episodeCount
        self.position = position
        self.duration = duration
        self.updatedAt = updatedAt
        self.deleted = deleted
    }

    public var isDeleted: Bool { deleted == true }

    public static func milliseconds(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1000).rounded() }
    public var date: Date { Date(timeIntervalSince1970: updatedAt / 1000) }
}

public struct SyncDocument: Codable, Equatable, Sendable {
    public var v = 1
    public var history: [String: SyncEntry] = [:]
    public var favorites: [String: SyncEntry] = [:]

    public init(history: [String: SyncEntry] = [:], favorites: [String: SyncEntry] = [:]) {
        self.history = history
        self.favorites = favorites
    }
}

public struct SyncSession: Codable, Equatable, Sendable {
    public var username: String
    public var token: String

    public init(username: String, token: String) {
        self.username = username
        self.token = token
    }
}

public enum SyncError: LocalizedError, Equatable {
    case server(String)
    /// The token was revoked or never valid: the user has to log in again.
    case unauthorized(String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .server(let message), .unauthorized(let message): message
        case .badResponse: "同步服务器没有正确响应"
        }
    }
}

/// Talks to the LibreTV sync worker (see sync/src/worker.js).
public struct SyncClient: Sendable {
    public let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    public func register(username: String, password: String) async throws -> SyncSession {
        try await post("v1/register", body: ["username": username, "password": password])
    }

    public func login(username: String, password: String) async throws -> SyncSession {
        try await post("v1/login", body: ["username": username, "password": password])
    }

    public func logout(token: String) async {
        let _: [String: Bool]? = try? await post("v1/logout", body: [String: String](), token: token)
    }

    /// Sends the whole local state; the server merges it with what other devices sent and returns the result.
    public func sync(_ document: SyncDocument, token: String) async throws -> SyncDocument {
        try await post("v1/sync", body: document, token: token)
    }

    private struct ErrorBody: Decodable { let error: String }

    private func post<Body: Encodable, Result: Decodable>(_ path: String, body: Body, token: String? = nil) async throws -> Result {
        var request = URLRequest(url: baseURL.appending(path: path), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error ?? "同步失败（\(http.statusCode)）"
            throw http.statusCode == 401 && token != nil ? SyncError.unauthorized(message) : SyncError.server(message)
        }
        guard let result = try? JSONDecoder().decode(Result.self, from: data) else { throw SyncError.badResponse }
        return result
    }
}
