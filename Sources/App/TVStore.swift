import Foundation
import Security

struct SavedTV: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var host: String
}

/// Names and addresses go to UserDefaults; key, passphrase and host key go to the Keychain.
@MainActor
final class TVStore: ObservableObject {
    @Published private(set) var tvs: [SavedTV] = []
    private let defaultsKey = "savedTVs"
    private let service = "TVSideload.credentials"

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let list = try? JSONDecoder().decode([SavedTV].self, from: data) {
            tvs = list
        }
    }

    func add(_ tv: SavedTV, credentials: TVCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        var item = query(tv.id)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemDelete(query(tv.id) as CFDictionary)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        tvs.append(tv)
        persist()
    }

    func credentials(for tv: SavedTV) -> TVCredentials? {
        var item = query(tv.id)
        item[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(TVCredentials.self, from: data)
    }

    func remove(_ tv: SavedTV) {
        SecItemDelete(query(tv.id) as CFDictionary)
        tvs.removeAll { $0.id == tv.id }
        persist()
    }

    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }

    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(tvs), forKey: defaultsKey)
    }
}
