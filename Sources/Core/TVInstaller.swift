import Foundation

struct TVCredentials: Codable, Equatable {
    var privateKey: String
    var passphrase: String
    var hostKey: Data?
}

enum InstallPhase: Equatable {
    case connecting
    case uploading(Double)
    case installing(String)
}

struct TVInstaller {
    var host: String
    var port = 9922
    var user = "prisoner"
    var tempDirectory = "/media/developer/temp"
    var lunaSend = "/usr/bin/luna-send-pub"

    /// Connects, checks the pinned host key and logs in.
    func connect(_ credentials: TVCredentials) throws -> SSHClient {
        let client = try SSHClient(host: host, port: port)
        if let pinned = credentials.hostKey, pinned != client.hostKey {
            throw SideloadError.hostKeyChanged
        }
        try client.authenticate(user: user, privateKey: credentials.privateKey, passphrase: credentials.passphrase)
        return client
    }

    static func validate(ipk: URL) throws {
        let handle = try FileHandle(forReadingFrom: ipk)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 8) == Data("!<arch>\n".utf8) else { throw SideloadError.invalidIPK }
    }

    func install(ipk: URL, credentials: TVCredentials,
                 phase: (InstallPhase) -> Void, isCancelled: () -> Bool) throws {
        try Self.validate(ipk: ipk)
        phase(.connecting)
        let client = try connect(credentials)
        defer { client.close() }

        // generated name: user-controlled file names never reach the TV shell
        let remote = "\(tempDirectory)/sideload-\(UUID().uuidString).ipk"
        try client.run("mkdir -p '\(tempDirectory)'")
        defer { _ = try? client.run("rm -f '\(remote)'") }

        client.setTimeout(seconds: 60)
        var lastPercent = -1
        try client.upload(file: ipk, to: remote, progress: { fraction in
            let percent = Int(fraction * 100)
            if percent != lastPercent {
                lastPercent = percent
                phase(.uploading(fraction))
            }
        }, isCancelled: isCancelled)

        let localSize = (try FileManager.default.attributesOfItem(atPath: ipk.path)[.size] as? NSNumber)?.int64Value
        let remoteSize = Int64(try client.run("wc -c < '\(remote)'").trimmingCharacters(in: .whitespacesAndNewlines))
        guard localSize == remoteSize else { throw SideloadError.transfer("حجم الملف على التلفاز لا يطابق الأصل") }
        if isCancelled() { throw SideloadError.cancelled }

        phase(.installing("بدء التثبيت"))
        client.setTimeout(seconds: 300)
        let payload = "{\"id\":\"com.ares.defaultName\",\"ipkUrl\":\"\(remote)\",\"subscribe\":true}"
        var outcome: InstallStatus?
        var json = ""
        try client.stream("\(lunaSend) -i luna://com.webos.appInstallService/dev/install '\(payload)'") { line in
            json += line
            // a reply may span several lines
            guard (try? JSONSerialization.jsonObject(with: Data(json.utf8))) != nil else { return true }
            let status = InstallStatus.parse(json)
            json = ""
            switch status {
            case .progress(let state):
                phase(.installing(state))
                return true
            case .installed, .failed:
                outcome = status
                return false
            case nil:
                return true
            }
        }
        switch outcome {
        case .installed: return
        case .failed(let reason): throw SideloadError.install(reason)
        default: throw SideloadError.install("انتهى الاتصال قبل تأكيد النتيجة")
        }
    }
}
