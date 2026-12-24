import CSSH
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Minimal blocking libssh2 wrapper. Use from one background thread only.
final class SSHClient {
    private var fd: Int32 = -1
    private var session: OpaquePointer?
    /// Set when a command was left running; closing its channel would block until it exits.
    private var abandonedCommand = false

    /// SHA-256 of the server host key
    private(set) var hostKey = Data()

    init(host: String, port: Int, timeoutSeconds: Int = 15) throws {
        _ = libssh2_init(0)
        fd = try Self.openSocket(host: host, port: port, timeoutSeconds: timeoutSeconds)
        guard let session = libssh2_session_init_ex(nil, nil, nil, nil) else {
            close()
            throw SideloadError.handshake
        }
        self.session = session
        libssh2_session_set_blocking(session, 1)
        libssh2_session_set_timeout(session, timeoutSeconds * 1000)
        guard libssh2_session_handshake(session, fd) == 0,
              let hash = libssh2_hostkey_hash(session, LIBSSH2_HOSTKEY_HASH_SHA256) else {
            close()
            throw SideloadError.handshake
        }
        hostKey = Data(bytes: hash, count: 32)
    }

    deinit { close() }

    func close() {
        if abandonedCommand && fd >= 0 {
            // drop the TCP connection first so that libssh2 cannot wait for the command
            shutdown(fd, Int32(SHUT_RDWR))
        }
        if let session {
            libssh2_session_disconnect_ex(session, 11, "bye", "")
            libssh2_session_free(session)
        }
        session = nil
        if fd >= 0 {
            #if canImport(Darwin)
            Darwin.close(fd)
            #else
            Glibc.close(fd)
            #endif
        }
        fd = -1
    }

    func setTimeout(seconds: Int) {
        if let session { libssh2_session_set_timeout(session, seconds * 1000) }
    }

    func authenticate(user: String, privateKey: String, passphrase: String) throws {
        let result = libssh2_userauth_publickey_frommemory(
            session, user, user.utf8.count,
            nil, 0,
            privateKey, privateKey.utf8.count,
            passphrase)
        guard result == 0 else { throw SideloadError.authentication }
    }

    private func openExec(_ command: String) throws -> OpaquePointer {
        guard let channel = libssh2_channel_open_ex(session, "session", 7, 2 * 1024 * 1024, 32768, nil, 0) else {
            throw SideloadError.transfer("تعذّر فتح قناة SSH")
        }
        guard libssh2_channel_process_startup(channel, "exec", 4, command, UInt32(command.utf8.count)) == 0 else {
            libssh2_channel_free(channel)
            throw SideloadError.transfer("رفض التلفاز تنفيذ الأمر")
        }
        // stderr is discarded so that it can never stall the channel
        libssh2_channel_handle_extended_data2(channel, LIBSSH2_CHANNEL_EXTENDED_DATA_IGNORE)
        return channel
    }

    /// Calls `onLine` for every output line until it returns false or the command ends.
    private func readLines(_ channel: OpaquePointer, onLine: (String) -> Bool) throws {
        var pending = Data()
        var buffer = [CChar](repeating: 0, count: 4096)
        while true {
            let count = libssh2_channel_read_ex(channel, 0, &buffer, buffer.count)
            if count == Int(LIBSSH2_ERROR_TIMEOUT) { throw SideloadError.timeout }
            if count < 0 { throw SideloadError.transfer("انقطع الاتصال (\(count))") }
            if count == 0 { break }
            buffer.withUnsafeBytes { pending.append(contentsOf: $0.prefix(count)) }
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                pending = Data(pending[pending.index(after: newline)...])
                if !onLine(line) { return }
            }
        }
        if !pending.isEmpty { _ = onLine(String(decoding: pending, as: UTF8.self)) }
    }

    func stream(_ command: String, onLine: (String) -> Bool) throws {
        let channel = try openExec(command)
        // `luna-send -i` never exits by itself, so the channel is released with the connection
        abandonedCommand = true
        try readLines(channel, onLine: onLine)
    }

    @discardableResult
    func run(_ command: String) throws -> String {
        let channel = try openExec(command)
        defer { libssh2_channel_free(channel) }
        var output: [String] = []
        try readLines(channel) { output.append($0); return true }
        libssh2_channel_close(channel)
        libssh2_channel_wait_closed(channel)
        let status = libssh2_channel_get_exit_status(channel)
        guard status == 0 else { throw SideloadError.transfer("فشل أمر على التلفاز (\(status))") }
        return output.joined(separator: "\n")
    }

    /// Streams a local file into `cat` on the TV (works without an SFTP server).
    func upload(file: URL, to remotePath: String,
                progress: (Double) -> Void, isCancelled: () -> Bool) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let total = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0

        let channel = try openExec("cat > '\(remotePath)'")
        defer { libssh2_channel_free(channel) }

        var sent: Int64 = 0
        while let chunk = try handle.read(upToCount: 32 * 1024), !chunk.isEmpty {
            if isCancelled() { throw SideloadError.cancelled }
            try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                let base = raw.bindMemory(to: CChar.self).baseAddress!
                var offset = 0
                while offset < raw.count {
                    let written = libssh2_channel_write_ex(channel, 0, base + offset, raw.count - offset)
                    guard written > 0 else { throw SideloadError.transfer("انقطع الاتصال أثناء الإرسال") }
                    offset += written
                }
            }
            sent += Int64(chunk.count)
            if total > 0 { progress(Double(sent) / Double(total)) }
        }
        libssh2_channel_send_eof(channel)
        libssh2_channel_wait_eof(channel)
        libssh2_channel_close(channel)
        libssh2_channel_wait_closed(channel)
        guard libssh2_channel_get_exit_status(channel) == 0 else {
            throw SideloadError.transfer("لم يتمكن التلفاز من حفظ الملف (قد تكون المساحة ممتلئة)")
        }
    }

    private static func openSocket(host: String, port: Int, timeoutSeconds: Int) throws -> Int32 {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { throw SideloadError.unreachable(host) }

        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else { throw SideloadError.unreachable(host) }
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif

        // non-blocking connect so that we control the timeout
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var connected = result == 0
        if !connected && errno == EINPROGRESS {
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            if poll(&descriptor, 1, Int32(timeoutSeconds * 1000)) == 1 {
                var error: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
                connected = error == 0
            }
        }
        guard connected else {
            #if canImport(Darwin)
            Darwin.close(fd)
            #else
            Glibc.close(fd)
            #endif
            throw SideloadError.unreachable(host)
        }
        _ = fcntl(fd, F_SETFL, flags)
        return fd
    }
}
