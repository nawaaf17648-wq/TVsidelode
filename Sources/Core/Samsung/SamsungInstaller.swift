import Foundation

struct SamsungDevice: Equatable {
    var duid: String
    var platformVersion: String
    var toolPath: String
}

struct SamsungInstaller {
    var host: String
    var port = 26101

    static let defaultToolPath = "/home/owner/share/tmp/sdk_tools"

    static func parseDUID(_ output: String) -> String? {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.range(of: "^[A-Z0-9]{8,64}$", options: .regularExpression) != nil }
    }

    static func value(_ key: String, in capability: String) -> String? {
        guard let range = capability.range(of: "\(key):[^\n\r\0]*", options: .regularExpression) else { return nil }
        return String(capability[range].dropFirst(key.count + 1))
    }

    private func connect() throws -> SDBClient { try SDBClient(host: host, port: port) }

    private func capability(_ client: SDBClient) -> (version: String, toolPath: String) {
        // very old TVs have no capability service
        let text = (try? client.output(of: "capability:")) ?? ""
        let version = Self.value("platform_version", in: text) ?? ""
        var path = Self.value("sdk_toolpath", in: text) ?? Self.defaultToolPath
        if path.range(of: "^/[A-Za-z0-9_./-]+$", options: .regularExpression) == nil { path = Self.defaultToolPath }
        return (version, path)
    }

    func identify() throws -> SamsungDevice {
        let client = try connect()
        defer { client.close() }
        let info = capability(client)
        let output = try client.output(of: "shell:0 getduid", until: { Self.parseDUID($0) != nil })
        guard let duid = Self.parseDUID(output) else { throw SamsungError("تعذّر قراءة رقم الجهاز (DUID).") }
        return SamsungDevice(duid: duid, platformVersion: info.version, toolPath: info.toolPath)
    }

    static func packageID(of package: Data) throws -> String {
        let bad = SamsungError("الملف ليس حزمة WGT صالحة (لا يحتوي config.xml).")
        guard let config = try Zip.read(package, where: { $0 == "config.xml" }).first else { throw bad }
        let text = String(decoding: config.data, as: UTF8.self)
        guard let tag = text.range(of: "<tizen:application\\s[^>]*>", options: .regularExpression),
              let attribute = text[tag].range(of: "\\spackage\\s*=\\s*[\"'][A-Za-z0-9]{10}[\"']", options: .regularExpression)
        else { throw bad }
        return String(text[attribute].dropLast().suffix(10))
    }

    func install(package: Data, signer: TizenSigner, profile: Data?,
                 phase: (InstallPhase) -> Void, isCancelled: () -> Bool) throws {
        phase(.installing("توقيع الحزمة"))
        let packageID = try Self.packageID(of: package)
        let signed = try signer.sign(package: package)

        phase(.connecting)
        let client = try connect()
        defer { client.close() }
        let info = capability(client)

        // Tizen 4 and older also need the certificate's device profile on the TV
        let version = info.version.split(separator: ".").prefix(2).joined(separator: ".")
        if let profile, let number = Double(version), number <= 4.0 {
            let folder = number < 3.0 ? "/home/developer" : info.toolPath
            try client.push(profile, to: "\(folder)/device-profile.xml", progress: { _ in }, isCancelled: isCancelled)
        }

        client.setTimeout(seconds: 60)
        let remote = "\(info.toolPath)/sideload.wgt"
        var last = -1
        try client.push(signed, to: remote, progress: { fraction in
            let percent = Int(fraction * 100)
            if percent != last { last = percent; phase(.uploading(fraction)) }
        }, isCancelled: isCancelled)

        phase(.installing("التثبيت على التلفاز"))
        client.setTimeout(seconds: 240)
        let output = try client.output(of: "shell:0 vd_appinstall \(packageID) \(remote)",
                                       until: { $0.lowercased().contains("spend time") })
        _ = try? client.output(of: "shell:0 rmfile \(remote)")
        try Self.check(output)
    }

    static func check(_ output: String) throws {
        let lower = output.lowercased()
        if lower.contains("install completed") { return }
        // keep the TV's own words: they tell the certificate problems apart
        let reply = output.split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
        if lower.contains("certificate") || lower.contains("signature") {
            throw SamsungError("التلفاز رفض الشهادة. إن كان التطبيق مثبتاً من قبل فاحذفه من التلفاز وأعد المحاولة.\nرد التلفاز:\n\(reply)")
        }
        throw SamsungError("فشل التثبيت. رد التلفاز:\n\(reply.isEmpty ? "لا يوجد رد" : reply)")
    }
}
