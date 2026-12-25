import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// An RSA key that can sign. The iOS app backs it with the Security framework.
protocol RSASigner {
    /// DER "RSAPublicKey" (PKCS#1)
    var publicKeyPKCS1: Data { get }
    /// RSASSA-PKCS1-v1_5 with SHA-512 over `message`
    func sign(_ message: Data) throws -> Data
}

#if canImport(CryptoKit)
func sha512(_ data: Data) -> Data { Data(SHA512.hash(data: data)) }
#endif

enum DER {
    static func node(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        if content.count < 128 {
            out.append(UInt8(content.count))
        } else {
            var length = content.count
            var bytes: [UInt8] = []
            while length > 0 { bytes.insert(UInt8(length & 255), at: 0); length >>= 8 }
            out.append(0x80 | UInt8(bytes.count))
            out.append(contentsOf: bytes)
        }
        return out + content
    }
    static func sequence(_ parts: [Data]) -> Data { node(0x30, parts.reduce(Data(), +)) }
    static func set(_ part: Data) -> Data { node(0x31, part) }
    static func oid(_ bytes: [UInt8]) -> Data { node(0x06, Data(bytes)) }
    static let null = Data([0x05, 0x00])
    static func bits(_ data: Data) -> Data { node(0x03, Data([0]) + data) }
}

enum CSR {
    static func pem(commonName: String, email: String? = nil, uris: [String] = [], key: RSASigner) throws -> String {
        var name = [DER.set(DER.sequence([DER.oid([0x55, 0x04, 0x03]), DER.node(0x0c, Data(commonName.utf8))]))]
        if let email {
            name.append(DER.set(DER.sequence([
                DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x01]), DER.node(0x16, Data(email.utf8))])))
        }
        let publicKey = DER.sequence([
            DER.sequence([DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]), DER.null]),
            DER.bits(key.publicKeyPKCS1)])
        var attributes = Data()
        if !uris.isEmpty {
            let names = DER.sequence(uris.map { DER.node(0x86, Data($0.utf8)) })
            let altName = DER.sequence([DER.oid([0x55, 0x1d, 0x11]), DER.node(0x04, names)])
            attributes = DER.sequence([
                DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x0e]),
                DER.set(DER.sequence([altName]))])
        }
        let info = DER.sequence([Data([0x02, 0x01, 0x00]), DER.sequence(name), publicKey, DER.node(0xa0, attributes)])
        let request = DER.sequence([
            info,
            DER.sequence([DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0d]), DER.null]),
            DER.bits(try key.sign(info))])
        let base64 = request.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE REQUEST-----\n\(base64)\n-----END CERTIFICATE REQUEST-----\n"
    }
}
