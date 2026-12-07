import Foundation
import LibreTVCore
import Observation
import Security

/// The signed-in sync account and when to sync: on launch and foregrounding, a little after local changes,
/// and every couple of minutes while open, so progress from another device shows up.
@MainActor
@Observable
final class SyncService {
    private(set) var session: SyncSession?
    /// Accounts signed in on this device, most recently used first. Each keeps its own history and favorites.
    private(set) var accounts: [String]
    private(set) var isSyncing = false
    private(set) var lastSynced: Date?
    private(set) var lastError: String?
    /// The "who's watching" screen; shown at every Apple TV launch when sync is set up.
    var isPickingAccount = false

    weak var app: AppModel?
    private let client: SyncClient?
    private var scheduled: Task<Void, Never>?

    private static let accountsKey = "syncAccounts.v1"
    private static let activeKey = "syncActiveAccount.v1"
    private static let legacyUsernameKey = "syncUsername.v1"
    private static let changeDelay: Duration = .seconds(15)

    init() {
        // LTV_SYNC_HOST in Config/Local.xcconfig, e.g. libretv-sync.example.workers.dev
        let host = (Bundle.main.object(forInfoDictionaryKey: "LTVSyncHost") as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        client = host.isEmpty || host.hasPrefix("$(") ? nil : URL(string: "https://\(host)").map { SyncClient(baseURL: $0) }
        let defaults = UserDefaults.standard
        Self.migrateSingleAccount(defaults)
        accounts = defaults.stringArray(forKey: Self.accountsKey) ?? []
        if let active = defaults.string(forKey: Self.activeKey), let token = TokenKeychain.read(active) {
            session = SyncSession(username: active, token: token)
        }
        #if os(tvOS)
        isPickingAccount = client != nil
        #endif
    }

    /// The first sync build kept one account, whose data lived in the guest's keys.
    private static func migrateSingleAccount(_ defaults: UserDefaults) {
        guard let username = defaults.string(forKey: legacyUsernameKey) else { return }
        if let token = TokenKeychain.read(legacyTokenAccount: true) {
            TokenKeychain.write(token, for: username)
            TokenKeychain.delete(legacyTokenAccount: true)
        }
        AppModel.copyProfileData(from: nil, to: username)
        defaults.set([username], forKey: accountsKey)
        defaults.set(username, forKey: activeKey)
        defaults.removeObject(forKey: legacyUsernameKey)
    }

    var isConfigured: Bool { client != nil }

    /// Signs in (or registers) and makes that account active. The very first account on a device takes over
    /// the guest's history, since that's usually the device owner's.
    func login(username: String, password: String, register: Bool) async throws {
        guard let client else { return }
        let newSession = register
            ? try await client.register(username: username, password: password)
            : try await client.login(username: username, password: password)
        TokenKeychain.write(newSession.token, for: newSession.username)
        let inheritGuest = accounts.isEmpty && session == nil
        remember(newSession.username)
        activate(newSession, copyingCurrent: inheritGuest)
        await syncNow()
    }

    /// Continues as a saved account, or as the guest with nil.
    func choose(_ username: String?) {
        var chosen: SyncSession?
        if let username {
            guard let token = TokenKeychain.read(username) else {
                // The Keychain lost its token: drop the account so it can be added again with the password.
                Task { await remove(username) }
                lastError = "\(username) 需要重新登录，请点「添加账号」"
                return
            }
            chosen = SyncSession(username: username, token: token)
            remember(username)
        }
        activate(chosen, copyingCurrent: false)
        Task { await syncNow() }
    }

    /// Signs the active account out of this device.
    func logout() async {
        guard let username = session?.username else { return }
        await remove(username)
    }

    /// Forgets an account on this device (its data stays on the server); the guest takes over if it was active.
    func remove(_ username: String) async {
        let token = TokenKeychain.read(username)
        TokenKeychain.delete(username)
        accounts.removeAll { $0 == username }
        UserDefaults.standard.set(accounts, forKey: Self.accountsKey)
        if session?.username == username { activate(nil, copyingCurrent: false) }
        AppModel.deleteProfileData(username)
        if let token { await client?.logout(token: token) }
    }

    private func remember(_ username: String) {
        accounts = [username] + accounts.filter { $0 != username }
        UserDefaults.standard.set(accounts, forKey: Self.accountsKey)
    }

    private func activate(_ newSession: SyncSession?, copyingCurrent: Bool) {
        scheduled?.cancel()
        scheduled = nil
        session = newSession
        lastSynced = nil
        lastError = nil
        UserDefaults.standard.set(newSession?.username, forKey: Self.activeKey)
        app?.switchProfile(to: newSession?.username, copyingCurrent: copyingCurrent)
        isPickingAccount = false
    }

    func localDataChanged() {
        guard session != nil, scheduled == nil else { return }
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: Self.changeDelay)
            guard !Task.isCancelled else { return }
            self?.scheduled = nil
            await self?.syncNow()
        }
    }

    func syncNow() async {
        guard let client, let session, let app, !isSyncing, !isPickingAccount else { return }
        scheduled?.cancel()
        scheduled = nil
        isSyncing = true
        defer { isSyncing = false }
        do {
            let merged = try await client.sync(app.syncDocument(), token: session.token)
            // The user may have switched accounts while this was in flight.
            guard self.session?.username == session.username else { return }
            app.apply(merged)
            lastSynced = Date()
            lastError = nil
        } catch SyncError.unauthorized(let message) {
            await remove(session.username)
            lastError = message
        } catch {
            lastError = error.localizedDescription
        }
    }
}

/// Sync tokens, one per account, kept in the Keychain rather than UserDefaults.
private enum TokenKeychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "LibreTV.sync", kSecAttrAccount as String: account]
    }

    private static func account(for username: String) -> String { "token:\(username)" }

    static func read(_ username: String) -> String? { read(account: account(for: username)) }
    static func read(legacyTokenAccount: Bool) -> String? { read(account: "token") }
    static func write(_ token: String, for username: String) { write(token, account: account(for: username)) }
    static func delete(_ username: String) { delete(account: account(for: username)) }
    static func delete(legacyTokenAccount: Bool) { delete(account: "token") }

    private static func read(account: String) -> String? {
        var item: CFTypeRef?
        var search = query(account)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(_ token: String, account: String) {
        delete(account: account)
        var item = query(account)
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func delete(account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
