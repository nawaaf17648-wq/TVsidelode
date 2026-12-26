import Foundation
#if canImport(Security)
import Security
#endif

/// Checks that a leaf certificate really was signed by the authority placed after it.
/// A chain that does not match is what TVs report as "Invalid certificate chain" <-3>.
enum CertChain {
    /// The signed part and the signature of a DER certificate
    static func parts(_ certificate: Data) -> (signed: Data, signature: Data)? {
        let bytes = [UInt8](certificate)
        /// Start of the content and end of the element at `offset`
        func element(_ offset: Int) -> (content: Int, end: Int)? {
            guard offset + 2 <= bytes.count else { return nil }
            var length = Int(bytes[offset + 1])
            var content = offset + 2
            if length >= 0x80 {
                let count = length & 0x7f
                guard count > 0, count <= 3, content + count <= bytes.count else { return nil }
                length = bytes[content..<content + count].reduce(0) { $0 << 8 | Int($1) }
                content += count
            }
            guard content + length <= bytes.count else { return nil }
            return (content, content + length)
        }
        guard let outer = element(0), let signed = element(outer.content),
              let algorithm = element(signed.end), let signature = element(algorithm.end),
              bytes[algorithm.end] == 0x03, signature.end > signature.content + 1 else { return nil }
        return (Data(bytes[outer.content..<signed.end]), Data(bytes[(signature.content + 1)..<signature.end]))
    }

#if canImport(Security)
    static func matches(_ chain: [String]) -> Bool {
        guard chain.count >= 2,
              let leaf = Data(base64Encoded: chain[0], options: .ignoreUnknownCharacters),
              let authority = Data(base64Encoded: chain[1], options: .ignoreUnknownCharacters),
              let certificate = SecCertificateCreateWithData(nil, authority as CFData),
              let key = SecCertificateCopyKey(certificate),
              let parts = parts(leaf) else { return false }
        let algorithms: [SecKeyAlgorithm] = [.rsaSignatureMessagePKCS1v15SHA256, .rsaSignatureMessagePKCS1v15SHA1,
                                             .rsaSignatureMessagePKCS1v15SHA384, .rsaSignatureMessagePKCS1v15SHA512]
        return algorithms.contains {
            SecKeyVerifySignature(key, $0, parts.signed as CFData, parts.signature as CFData, nil)
        }
    }
#endif
}
