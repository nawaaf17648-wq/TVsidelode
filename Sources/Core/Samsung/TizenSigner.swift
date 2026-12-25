import Foundation

/// Adds Tizen's two XML signatures (author, then distributor) to a .wgt.
struct TizenSigner {
    struct Identity {
        var key: RSASigner
        /// Base64 DER certificates, leaf first
        var chain: [String]
    }

    var author: Identity
    var distributor: Identity

    private static let namespace = "http://www.w3.org/2000/09/xmldsig#"
    private static let authorProp = "aXbSAVgmAz0GsBUeZ1UmNDRrxkWhDUVGb45dZcNRq429wX3X+x6kaXT3NdNDTSNVTU+ypkysPMGvQY10fG1EWQ=="
    private static let distributorProp = "/r5npk2VVA46QFJnejgONBEh4BWtjrtu9x/IFeLksjWyGmB/cMWKSJWQl7aU3YRQRZ3AesG8gF7qGyvKX9Snig=="

    func sign(package: Data) throws -> Data {
        let files = try Zip.read(package)
            .filter { !Self.isSignature($0.name) }
            .sorted { $0.name.utf16.lexicographicallyPrecedes($1.name.utf16) }
        let authored = [try signature("AuthorSignature", files, author, Self.authorProp, "author", "author-signature.xml")] + files
        let complete = [try signature("DistributorSignature", authored, distributor, Self.distributorProp,
                                      "distributor", "signature1.xml")] + authored
        return Zip.write(complete)
    }

    static func isSignature(_ name: String) -> Bool {
        name.range(of: "^(author-signature|signature[0-9]+)\\.xml$", options: .regularExpression) != nil
    }

    /// Same characters as JavaScript's encodeURIComponent
    static func encode(_ name: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    }

    private static func wrap(_ text: String) -> String {
        var out = ""
        var rest = Substring(text)
        while rest.count >= 76 {
            out += rest.prefix(76) + "\n"
            rest = rest.dropFirst(76)
        }
        return out + rest
    }

    private func reference(_ uri: String, _ digest: String) -> String {
        var out = "<Reference URI=\"\(uri)\">\n"
        if uri == "#prop" {
            out += "<Transforms>\n<Transform Algorithm=\"http://www.w3.org/2006/12/xml-c14n11\"></Transform>\n</Transforms>\n"
        }
        out += "<DigestMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#sha512\"></DigestMethod>\n"
        out += "<DigestValue>\(Self.wrap(digest))</DigestValue>\n</Reference>\n"
        return out
    }

    private func signature(_ id: String, _ files: [Zip.Entry], _ identity: Identity,
                           _ propDigest: String, _ role: String, _ fileName: String) throws -> Zip.Entry {
        var references = ""
        for file in files {
            references += reference(Self.encode(file.name), sha512(file.data).base64EncodedString())
        }
        references += reference("#prop", propDigest)

        var signedInfo = "<SignedInfo>\n"
        signedInfo += "<CanonicalizationMethod Algorithm=\"http://www.w3.org/2001/10/xml-exc-c14n#\"></CanonicalizationMethod>\n"
        signedInfo += "<SignatureMethod Algorithm=\"http://www.w3.org/2001/04/xmldsig-more#rsa-sha512\"></SignatureMethod>\n"
        signedInfo += references
        signedInfo += "</SignedInfo>\n"
        var canonical = signedInfo.replacingOccurrences(of: "<SignedInfo>", with: "<SignedInfo xmlns=\"\(Self.namespace)\">")
        canonical.removeLast()
        let value = try identity.key.sign(Data(canonical.utf8)).base64EncodedString()

        var keyInfo = "<KeyInfo>\n<X509Data>"
        for certificate in identity.chain {
            keyInfo += "\n<X509Certificate>\n\(Self.wrap(certificate))\n</X509Certificate>"
        }
        keyInfo += "\n</X509Data>\n</KeyInfo>\n"

        let parts: [String] = [
            "<Signature xmlns=\"\(Self.namespace)\" Id=\"\(id)\">\n",
            signedInfo,
            "<SignatureValue>\n\(Self.wrap(value))\n</SignatureValue>\n",
            keyInfo,
            "<Object Id=\"prop\">",
            "<SignatureProperties xmlns:dsp=\"http://www.w3.org/2009/xmldsig-properties\">",
            "<SignatureProperty Id=\"profile\" Target=\"#\(id)\">",
            "<dsp:Profile URI=\"http://www.w3.org/ns/widgets-digsig#profile\"></dsp:Profile>",
            "</SignatureProperty>",
            "<SignatureProperty Id=\"role\" Target=\"#\(id)\">",
            "<dsp:Role URI=\"http://www.w3.org/ns/widgets-digsig#role-\(role)\"></dsp:Role>",
            "</SignatureProperty>",
            "<SignatureProperty Id=\"identifier\" Target=\"#\(id)\">",
            "<dsp:Identifier></dsp:Identifier></SignatureProperty></SignatureProperties></Object>\n",
            "</Signature>\n",
        ]
        let xml = parts.joined()
        return Zip.Entry(name: fileName, data: Data(xml.utf8))
    }
}
