import Foundation
import Darwin

enum Pairing {
    /// Downloads the (passphrase-encrypted) key, logs in once and pins the host key.
    static func pair(host: String, passphrase: String) async throws -> TVCredentials {
        guard let url = URL(string: "http://\(host):9991/webos_rsa") else {
            throw SideloadError.unreachable(host)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 10
        let pem: String
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SideloadError.keyServer }
            pem = String(decoding: data, as: UTF8.self)
        } catch {
            throw SideloadError.keyServer
        }
        guard pem.contains("PRIVATE KEY") else { throw SideloadError.keyServer }

        return try await Task.detached {
            var credentials = TVCredentials(privateKey: pem, passphrase: passphrase)
            let client = try TVInstaller(host: host).connect(credentials)
            credentials.hostKey = client.hostKey
            client.close()
            return credentials
        }.value
    }
}

enum LANScanner {
    /// Addresses on the Wi-Fi /24 subnet with the developer-mode SSH port open.
    static func scan(port: UInt16 = 9922) async -> [String] {
        guard let own = wifiAddress(), let dot = own.lastIndex(of: ".") else { return [] }
        let prefix = own[...dot]
        return await withCheckedContinuation { continuation in
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 32
            let lock = NSLock()
            var found: [String] = []
            for last in 1...254 {
                let host = "\(prefix)\(last)"
                queue.addOperation {
                    if isOpen(host: host, port: port) {
                        lock.lock(); found.append(host); lock.unlock()
                    }
                }
            }
            queue.addBarrierBlock { continuation.resume(returning: found.sorted()) }
        }
    }

    private static func isOpen(host: String, port: UInt16) -> Bool {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &address.sin_addr)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&descriptor, 1, 700) == 1 else { return false }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
        return error == 0
    }

    static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var pointer = list
        while let entry = pointer?.pointee {
            if String(cString: entry.ifa_name) == "en0",
               let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) {
                var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    return String(cString: name)
                }
            }
            pointer = entry.ifa_next
        }
        return nil
    }
}
