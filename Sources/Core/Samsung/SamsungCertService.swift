import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Samsung's certificate service, the same one Tizen Studio's Certificate Manager uses.
struct SamsungCertService {
    static let authorCAName = "vd_tizen_dev_author_ca.cer"
    static let distributorCAName = "vd_tizen_dev_public2.crt"
    private static let base = "https://svdca.samsungqbe.com/apis"
    private static let extensionInfoURL = "https://download.tizen.org/sdk/tizenstudio/official/extension_info.xml"
    private static let fallbackExtensionURL = "https://download.tizen.org/sdk/extensions/tizen-certificate-extension_2.0.75.zip"

    /// The extension Samsung publishes now. Its authorities change, so the version is not fixed here.
    private static func currentExtensionURL() async -> URL {
        let fallback = URL(string: fallbackExtensionURL)!
        guard let data = try? await fetch(URLRequest(url: URL(string: extensionInfoURL)!)) else { return fallback }
        for block in String(decoding: data, as: UTF8.self).components(separatedBy: "</extension>")
        where block.contains("Samsung Certificate Extension") {
            guard let open = block.range(of: "<repository>"),
                  let close = block.range(of: "</repository>", range: open.upperBound..<block.endIndex),
                  let url = URL(string: block[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)),
                  url.scheme == "https", url.host == "download.tizen.org" else { continue }
            return url
        }
        return fallback
    }

    var token: String
    var userID: String

    /// PEM text or raw DER to the base64 DER that goes into a signature
    static func certificate(_ data: Data) throws -> String {
        let text = String(decoding: data, as: UTF8.self)
        if let begin = text.range(of: "-----BEGIN CERTIFICATE-----"),
           let end = text.range(of: "-----END CERTIFICATE-----", range: begin.upperBound..<text.endIndex) {
            return text[begin.upperBound..<end.lowerBound].filter { !$0.isWhitespace }
        }
        guard data.first == 0x30 else { throw SamsungError("رد غير متوقع من خدمة شهادات سامسونج.") }
        return data.base64EncodedString()
    }

    /// The public intermediate certificates, from Samsung's certificate extension (zip in zip in jar).
    static func downloadCAs() async throws -> (author: String, distributor: String) {
        let outer = try await fetch(URLRequest(url: await currentExtensionURL()))
        let failed = SamsungError("تعذّر استخراج شهادات سامسونج.")
        guard let middle = try Zip.read(outer, where: { $0.hasSuffix(".zip") }).first else { throw failed }
        var found: [String: Data] = [:]
        for jar in try Zip.read(middle.data, where: { $0.hasSuffix(".jar") }) {
            for entry in try Zip.read(jar.data, where: { $0.hasSuffix(authorCAName) || $0.hasSuffix(distributorCAName) }) {
                found[String(entry.name.split(separator: "/").last ?? "")] = entry.data
            }
        }
        guard let author = found[authorCAName], let distributor = found[distributorCAName] else { throw failed }
        return (try certificate(author), try certificate(distributor))
    }

    func authorCertificate(csr: String) async throws -> String {
        try Self.certificate(try await post("v3/authors", csr: csr, fileName: "author.csr", extra: [:]))
    }

    /// Returns the certificate and the device profile that older TVs need.
    func distributorCertificate(csr: String) async throws -> (certificate: String, profile: Data) {
        let extra = ["privilege_level": "public", "developer_type": "Individual"]
        let profile = try await post("v1/distributors", csr: csr, fileName: "distributor.csr", extra: extra)
        let certificate = try await post("v3/distributors", csr: csr, fileName: "distributor.csr", extra: extra)
        return (try Self.certificate(certificate), profile)
    }

    private func post(_ path: String, csr: String, fileName: String, extra: [String: String]) async throws -> Data {
        let boundary = "tvsideload-\(UUID().uuidString)"
        var body = Data()
        var fields = ["access_token": token, "user_id": userID, "platform": "VD"]
        fields.merge(extra) { $1 }
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"csr\"; filename=\"\(fileName)\"\r\nContent-Type: application/octet-stream\r\n\r\n\(csr)\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: URL(string: "\(Self.base)/\(path)")!)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return try await Self.fetch(request)
    }

    private static func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw SamsungError("خدمة سامسونج رفضت الطلب (\(status)): \(String(decoding: data.prefix(200), as: UTF8.self))")
        }
        return data
    }
}

/// What Samsung's sign-in page posts back to the app
struct SamsungSignIn: Equatable {
    var token: String
    var userID: String
    var email: String?

    static let port: UInt16 = 4794

    static func url(state: String) -> URL {
        var parts = URLComponents(string: "https://account.samsung.com/accounts/be1dce529476c1a6d407c4c7578c31bd/signInGate")!
        parts.queryItems = [
            URLQueryItem(name: "locale", value: ""),
            URLQueryItem(name: "clientId", value: "v285zxnl3h"),
            URLQueryItem(name: "redirect_uri", value: "http://localhost:\(port)/signin/callback"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "tokenType", value: "TOKEN")
        ]
        return parts.url!
    }

    /// Form body "state=…&code=<percent-encoded JSON>"
    static func parse(body: String, state: String) -> SamsungSignIn? {
        var fields: [String: String] = [:]
        for part in body.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { fields[pair[0]] = pair[1].removingPercentEncoding ?? pair[1] }
        }
        guard fields["state"] == state, let code = fields["code"],
              let json = try? JSONSerialization.jsonObject(with: Data(code.utf8)) as? [String: Any],
              let token = json["access_token"] as? String,
              let userID = json["userId"] as? String else { return nil }
        return SamsungSignIn(token: token, userID: userID, email: json["inputEmailID"] as? String)
    }
}
