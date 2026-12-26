import Foundation
import Security

struct SamsungTV: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var host: String
    var model: String
    var duid: String
}

/// RSA key held as data so that it can live in the Keychain
struct RSAKey: RSASigner {
    let data: Data
    private let key: SecKey
    let publicKeyPKCS1: Data

    init(data: Data) throws {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                         kSecAttrKeyClass as String: kSecAttrKeyClassPrivate]
        guard let key = SecKeyCreateWithData(data as CFData, attributes as CFDictionary, nil),
              let publicKey = SecKeyCopyPublicKey(key),
              let publicData = SecKeyCopyExternalRepresentation(publicKey, nil) else {
            throw SamsungError("تعذّر قراءة مفتاح التوقيع.")
        }
        self.data = data
        self.key = key
        publicKeyPKCS1 = publicData as Data
    }

    static func generate() throws -> RSAKey {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                         kSecAttrKeySizeInBits as String: 2048]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
              let data = SecKeyCopyExternalRepresentation(key, nil) else {
            throw SamsungError("تعذّر إنشاء مفتاح التوقيع.")
        }
        return try RSAKey(data: data as Data)
    }

    func sign(_ message: Data) throws -> Data {
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA512, message as CFData, nil) else {
            throw SamsungError("فشل التوقيع.")
        }
        return signature as Data
    }
}

struct SigningIdentity: Codable {
    var authorKey: Data
    var authorChain: [String]
    var distributorKey: Data
    var distributorChain: [String]
    var profile: Data
    var duids: [String]

    func signer() throws -> TizenSigner {
        TizenSigner(author: .init(key: try RSAKey(data: authorKey), chain: authorChain),
                    distributor: .init(key: try RSAKey(data: distributorKey), chain: distributorChain))
    }
}

@MainActor
final class SamsungStore: ObservableObject {
    @Published private(set) var tvs: [SamsungTV] = []
    @Published private(set) var identity: SigningIdentity?
    private let tvKey = "samsungTVs"
    private let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: "TVSideload.samsung",
                                        kSecAttrAccount as String: "identity"]

    init() {
        if let data = UserDefaults.standard.data(forKey: tvKey),
           let list = try? JSONDecoder().decode([SamsungTV].self, from: data) {
            tvs = list
        }
        var item = query
        item[kSecReturnData as String] = true
        var result: AnyObject?
        if SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            identity = try? JSONDecoder().decode(SigningIdentity.self, from: data)
        }
    }

    func add(_ tv: SamsungTV) {
        tvs.removeAll { $0.duid == tv.duid }
        tvs.append(tv)
        persist()
    }

    func remove(_ tv: SamsungTV) {
        tvs.removeAll { $0.id == tv.id }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(tvs), forKey: tvKey)
    }

    /// Asks Samsung for certificates covering every saved TV.
    /// The author key is kept, otherwise installed apps could no longer be updated.
    func prepareCertificate(with signIn: SamsungSignIn) async throws {
        let service = SamsungCertService(token: signIn.token, userID: signIn.userID)
        let cas = try await SamsungCertService.downloadCAs()

        let authorKey: RSAKey
        let authorChain: [String]
        if let identity {
            authorKey = try RSAKey(data: identity.authorKey)
            authorChain = try Self.matched(identity.authorChain, with: cas.author)
        } else {
            authorKey = try RSAKey.generate()
            let csr = try CSR.pem(commonName: "TVSideload", key: authorKey)
            authorChain = try Self.matched([try await service.authorCertificate(csr: csr)], with: cas.author)
        }

        let distributorKey = try RSAKey.generate()
        let duids = Array(Set((identity?.duids ?? []) + tvs.map(\.duid))).sorted()
        let csr = try CSR.pem(commonName: "TizenSDK", email: signIn.email ?? "user@example.com",
                              uris: ["URN:tizen:packageid="] + duids.map { "URN:tizen:deviceid=\($0)" },
                              key: distributorKey)
        let issued = try await service.distributorCertificate(csr: csr)

        let new = SigningIdentity(authorKey: authorKey.data, authorChain: authorChain,
                                  distributorKey: distributorKey.data,
                                  distributorChain: try Self.matched([issued.certificate], with: cas.distributor),
                                  profile: issued.profile, duids: duids)
        try save(new)
    }

    /// Certificates saved by older versions can carry an outdated authority. It is replaced here,
    /// keeping the same keys, so no new sign-in is needed.
    func repairedIdentity() async throws -> SigningIdentity {
        guard var current = identity else { throw SamsungError("جهّز الشهادة أولاً.") }
        if CertChain.matches(current.authorChain), CertChain.matches(current.distributorChain) { return current }
        let cas = try await SamsungCertService.downloadCAs()
        current.authorChain = try Self.matched(current.authorChain, with: cas.author)
        current.distributorChain = try Self.matched(current.distributorChain, with: cas.distributor)
        try save(current)
        return current
    }

    /// The leaf followed by the authority that signed it: the newest one, or else the saved one.
    private static func matched(_ chain: [String], with latest: String) throws -> [String] {
        let new = [chain[0], latest]
        if CertChain.matches(new) { return new }
        if CertChain.matches(chain) { return chain }
        throw SamsungError("شهادة سامسونج لا تطابق الشهادة الوسيطة. أرسل هذه الرسالة للمطوّر.")
    }

    private func save(_ new: SigningIdentity) throws {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = try JSONEncoder().encode(new)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw SamsungError("تعذّر حفظ الشهادة في الجوال.")
        }
        identity = new
    }
}
