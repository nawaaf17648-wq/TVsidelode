import Foundation
import Security

@MainActor
final class AccountStore: ObservableObject {
    enum State: Equatable {
        case checking
        case signedOut
        case offline
        case signedIn(AccountUser)
    }

    @Published private(set) var state: State = .checking
    /// Accounts waiting for the owner
    @Published private(set) var requests = 0
    private var settling = false
    /// The newest version the owner has published
    @Published private(set) var release: Release?
    private var queueKey: String { "queue:" + (UserDefaults.standard.string(forKey: "userId") ?? "") }

    /// Finished installs not yet taken off the balance (kept while offline)
    private var owedKey: String { "owed:" + (UserDefaults.standard.string(forKey: "userId") ?? "") }
    let api = AccountAPI()
    private(set) var token: String? = Keychain.read()

    var user: AccountUser? {
        if case .signedIn(let user) = state { return user }
        return nil
    }

    func authenticate(register: Bool, username: String, password: String) async throws {
        let reply = try await api.call(register ? "app_register" : "app_login",
                                       ["p_username": username, "p_password": password])
        guard let token = reply.token, let user = reply.user else { throw AccountError(code: "bad_reply") }
        self.token = token
        Keychain.save(token)
        UserDefaults.standard.set(user.id, forKey: "userId")
        state = .signedIn(user)
    }

    /// Asks the server for the current subscription. Access is never decided from the phone's clock.
    @discardableResult
    func refresh() async -> Bool {
        guard let token else { state = .signedOut; return false }
        if let latest = try? await api.call("app_version", [:]).release { release = latest }
        do {
            try await settle()
            guard let user = try await api.call("app_me", ["p_token": token]).user else {
                state = .offline
                return false
            }
            UserDefaults.standard.set(user.id, forKey: "userId")
            state = .signedIn(user)
            if user.isOwner { await countRequests() }
            return user.allowed
        } catch let error as AccountError where error.code == "signed_out" {
            forget()
        } catch {
            state = .offline
        }
        return false
    }

    /// Called after every successful install.
    func useFile(app: String, brand: String) async {
        UserDefaults.standard.set(queue + [["app": app, "brand": brand]], forKey: queueKey)
        await refresh()
    }

    private var queue: [[String: String]] {
        UserDefaults.standard.array(forKey: queueKey) as? [[String: String]] ?? []
    }

    private func take(_ token: String, _ details: [String: String]) async throws {
        var arguments: [String: Any] = ["p_token": token]
        for (key, value) in details { arguments["p_" + key] = value }
        do {
            _ = try await api.call("app_use_file", arguments)
        } catch let error as AccountError where error.code == "server 404" {
            // the database has not had update-features.sql yet
            _ = try await api.call("app_use_file", ["p_token": token])
        }
    }

    private func settle() async throws {
        guard !settling, let token else { return }
        settling = true
        defer { settling = false }
        while UserDefaults.standard.integer(forKey: owedKey) > 0 {
            try await take(token, [:])
            UserDefaults.standard.set(UserDefaults.standard.integer(forKey: owedKey) - 1, forKey: owedKey)
        }
        while let next = queue.first {
            try await take(token, next)
            UserDefaults.standard.set(Array(queue.dropFirst()), forKey: queueKey)
        }
    }

    /// The "I have paid" button
    func requestActivation() async {
        if let token { _ = try? await api.call("app_request", ["p_token": token]) }
    }

    private func countRequests() async {
        guard let token, let users = try? await api.call("app_admin_list", ["p_token": token]).users else { return }
        requests = users.filter { $0.status == .pending || $0.status == .expired }.count
    }

    func signOut() async {
        if let token { _ = try? await api.call("app_logout", ["p_token": token]) }
        forget()
    }

    private func forget() {
        token = nil
        requests = 0
        Keychain.save(nil)
        state = .signedOut
    }
}

private enum Keychain {
    static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "TVSideload.account",
        kSecAttrAccount as String: "session"
    ]

    static func read() -> String? {
        var item = query
        item[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String?) {
        SecItemDelete(query as CFDictionary)
        guard let token else { return }
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
