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
        state = .signedIn(user)
    }

    /// Asks the server for the current subscription. Access is never decided from the phone's clock.
    @discardableResult
    func refresh() async -> Bool {
        guard let token else { state = .signedOut; return false }
        do {
            guard let user = try await api.call("app_me", ["p_token": token]).user else {
                state = .offline
                return false
            }
            state = .signedIn(user)
            return user.allowed
        } catch let error as AccountError where error.code == "signed_out" {
            forget()
        } catch {
            state = .offline
        }
        return false
    }

    func signOut() async {
        if let token { _ = try? await api.call("app_logout", ["p_token": token]) }
        forget()
    }

    private func forget() {
        token = nil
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
