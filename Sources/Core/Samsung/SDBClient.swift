import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Samsung's "sdb" (an ADB dialect) spoken directly to the TV. One stream at a time, one thread.
final class SDBClient {
    private enum Command {
        static let connect: UInt32 = 0x4e584e43, open: UInt32 = 0x4e45504f, okay: UInt32 = 0x59414b4f
        static let close: UInt32 = 0x45534c43, write: UInt32 = 0x45545257, auth: UInt32 = 0x48545541
    }

    private struct Packet { var command, arg0, arg1: UInt32; var data: Data }

    private var fd: Int32 = -1
    private var maxPayload = 4096
    private var nextID: UInt32 = 1
    private var localID: UInt32 = 0
    private var remoteID: UInt32 = 0
    private var inbox: [Data] = []
    private var closedByPeer = false

    private static let lost = SamsungError("انقطع الاتصال بالتلفاز أو انتهت المهلة.")

    init(host: String, port: Int = 26101) throws {
        do {
            fd = try SSHClient.openSocket(host: host, port: port, timeoutSeconds: 8)
        } catch {
            throw SamsungError("تعذّر الاتصال بالتلفاز. تأكد أن Developer mode مفعّل، وأن Host PC IP هو عنوان جوالك، ثم أعد تشغيل التلفاز بالضغط المطول على زر التشغيل.")
        }
        setTimeout(seconds: 15)
        try send(Command.connect, 0x01000000, 65536, Data("host::\0".utf8))
        let reply: Packet
        do { reply = try receive() } catch {
            throw SamsungError("التلفاز رفض الاتصال. تأكد أن Host PC IP في Developer mode هو عنوان جوالك الحالي ثم أعد تشغيل التلفاز.")
        }
        guard reply.command == Command.connect else {
            throw SamsungError(reply.command == Command.auth ? "التلفاز يطلب مصادقة غير مدعومة." : "رد غير متوقع من التلفاز.")
        }
        maxPayload = max(1024, min(Int(reply.arg1), 65536))
    }

    deinit { close() }

    func close() {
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
        var time = timeval()
        time.tv_sec = numericCast(seconds)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    // MARK: packets

    private func send(_ command: UInt32, _ arg0: UInt32, _ arg1: UInt32, _ data: Data = Data()) throws {
        var packet = Data()
        let checksum = data.reduce(UInt32(0)) { $0 &+ UInt32($1) }
        for value in [command, arg0, arg1, UInt32(data.count), checksum, command ^ 0xffffffff] {
            for shift in [0, 8, 16, 24] { packet.append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
        }
        packet.append(data)
        try packet.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                #if canImport(Darwin)
                let flags: Int32 = 0
                #else
                let flags = Int32(MSG_NOSIGNAL)
                #endif
                let written = Foundation_send(fd, raw.baseAddress! + offset, raw.count - offset, flags)
                guard written > 0 else { throw Self.lost }
                offset += written
            }
        }
    }

    private func readExactly(_ count: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let got = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + offset, count - offset, 0) }
            guard got > 0 else { throw Self.lost }
            offset += got
        }
        return Data(buffer)
    }

    private func receive() throws -> Packet {
        let header = [UInt8](try readExactly(24))
        func word(_ index: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(header[index * 4 + $1]) << UInt32(8 * $1) }
        }
        let length = Int(word(3))
        guard length <= 1 << 20 else { throw Self.lost }
        return Packet(command: word(0), arg0: word(1), arg1: word(2), data: length > 0 ? try readExactly(length) : Data())
    }

    /// Handles one packet for the current stream. Returns true when it was an acknowledgement.
    @discardableResult
    private func pump() throws -> Bool {
        let packet = try receive()
        guard packet.arg1 == localID else {
            if packet.command == Command.write { try send(Command.close, 0, packet.arg0) }
            return false
        }
        switch packet.command {
        case Command.okay:
            remoteID = packet.arg0
            return true
        case Command.write:
            try send(Command.okay, localID, packet.arg0)
            inbox.append(packet.data)
        case Command.close:
            closedByPeer = true
        default:
            break
        }
        return false
    }

    // MARK: streams

    private func open(_ service: String) throws {
        localID = nextID
        nextID += 1
        remoteID = 0
        inbox = []
        closedByPeer = false
        try send(Command.open, localID, 0, Data((service + "\0").utf8))
        while remoteID == 0 {
            try pump()
            if closedByPeer { throw SamsungError("رفض التلفاز الخدمة: \(service.prefix(30))") }
        }
    }

    private func read() throws -> Data? {
        while inbox.isEmpty {
            if closedByPeer { return nil }
            try pump()
        }
        return inbox.removeFirst()
    }

    private func write(_ data: Data) throws {
        try send(Command.write, localID, remoteID, data)
        while !(try pump()) {
            if closedByPeer { throw Self.lost }
        }
    }

    private func finish() throws {
        if !closedByPeer { try send(Command.close, localID, remoteID) }
    }

    /// Runs a service and returns its output, stopping early when `done` accepts it.
    func output(of service: String, until done: (String) -> Bool = { _ in false }) throws -> String {
        try open(service)
        var collected = Data()
        while let chunk = try read() {
            collected.append(chunk)
            if done(String(decoding: collected, as: UTF8.self)) { break }
        }
        try finish()
        return String(decoding: collected, as: UTF8.self)
    }

    /// The "sync:" file transfer of ADB
    func push(_ data: Data, to path: String, progress: (Double) -> Void, isCancelled: () -> Bool) throws {
        try open("sync:")
        func header(_ id: String, _ value: Int) -> Data {
            var out = Data(id.utf8)
            for shift in [0, 8, 16, 24] { out.append(UInt8(truncatingIfNeeded: value >> shift)) }
            return out
        }
        var pending = Data()
        func flush(all: Bool) throws {
            while pending.count >= maxPayload || (all && !pending.isEmpty) {
                let piece = Data(pending.prefix(maxPayload))
                pending = Data(pending.dropFirst(piece.count))
                try write(piece)
            }
        }
        let target = Data("\(path),33188".utf8)
        pending.append(header("SEND", target.count) + target)
        var offset = 0
        while offset < data.count {
            if isCancelled() { throw SideloadError.cancelled }
            let size = min(32 * 1024, data.count - offset)
            let start = data.startIndex + offset
            pending.append(header("DATA", size))
            pending.append(data[start..<(start + size)])
            offset += size
            try flush(all: false)
            progress(Double(offset) / Double(data.count))
        }
        pending.append(header("DONE", Int(Date().timeIntervalSince1970)))
        try flush(all: true)
        var reply = Data()
        while reply.count < 8, let chunk = try read() { reply.append(chunk) }
        guard reply.prefix(4) == Data("OKAY".utf8) else { throw SamsungError("رفض التلفاز حفظ الملف.") }
        try write(header("QUIT", 0))
        try finish()
    }
}

#if canImport(Darwin)
private let Foundation_send = Darwin.send
#else
private let Foundation_send = Glibc.send
#endif
