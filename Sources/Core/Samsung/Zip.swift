import Foundation
import zlib

/// Just enough ZIP for .wgt files and Samsung's certificate extension: read stored/deflated, write stored.
enum Zip {
    struct Entry {
        var name: String
        var data: Data
    }

    static let limit = 600 * 1024 * 1024

    static func read(_ archive: Data, where include: (String) -> Bool = { _ in true }) throws -> [Entry] {
        let bytes = Data(archive)
        let bad = SamsungError("الملف ليس حزمة مضغوطة صالحة.")
        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= bytes.count else { throw bad }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8
        }
        func u32(_ at: Int) throws -> Int { try u16(at) | u16(at + 2) << 16 }

        guard bytes.count >= 22 else { throw bad }
        var end = bytes.count - 22
        while try u32(end) != 0x06054b50 {
            end -= 1
            if end < 0 || bytes.count - end > 70_000 { throw bad }
        }
        let count = try u16(end + 10)
        var cursor = try u32(end + 16)
        var total = 0
        var entries: [Entry] = []

        for _ in 0..<count {
            guard try u32(cursor) == 0x02014b50 else { throw bad }
            let method = try u16(cursor + 10)
            let packed = try u32(cursor + 20)
            let size = try u32(cursor + 24)
            let nameLength = try u16(cursor + 28)
            let extra = try u16(cursor + 30)
            let comment = try u16(cursor + 32)
            let local = try u32(cursor + 42)
            guard cursor + 46 + nameLength <= bytes.count else { throw bad }
            let name = String(decoding: bytes[(cursor + 46)..<(cursor + 46 + nameLength)], as: UTF8.self)
            cursor += 46 + nameLength + extra + comment

            if name.hasSuffix("/") || !include(name) { continue }
            total += size
            guard total <= limit else { throw SamsungError("الحزمة كبيرة جداً.") }
            guard try u32(local) == 0x04034b50 else { throw bad }
            let start = try local + 30 + u16(local + 26) + u16(local + 28)
            guard start + packed <= bytes.count else { throw bad }
            let raw = Data(bytes[start..<(start + packed)])
            switch method {
            case 0: entries.append(Entry(name: name, data: raw))
            case 8: entries.append(Entry(name: name, data: try inflate(raw, size: size)))
            default: throw SamsungError("طريقة ضغط غير مدعومة في الحزمة.")
            }
        }
        return entries
    }

    private static func inflate(_ input: Data, size: Int) throws -> Data {
        if size == 0 { return Data() }
        var source = [UInt8](input)
        var output = [UInt8](repeating: 0, count: size)
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw SamsungError("تعذّر فك الضغط.")
        }
        defer { inflateEnd(&stream) }
        let status: Int32 = source.withUnsafeMutableBufferPointer { input in
            output.withUnsafeMutableBufferPointer { out in
                stream.next_in = input.baseAddress
                stream.avail_in = uInt(input.count)
                stream.next_out = out.baseAddress
                stream.avail_out = uInt(out.count)
                return zlib.inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, Int(stream.total_out) == size else { throw SamsungError("الحزمة تالفة.") }
        return Data(output)
    }

    static func write(_ entries: [Entry]) -> Data {
        var body = Data()
        var directory = Data()
        func le16(_ value: Int, _ data: inout Data) { data.append(contentsOf: [UInt8(value & 255), UInt8(value >> 8 & 255)]) }
        func le32(_ value: Int, _ data: inout Data) { le16(value & 0xffff, &data); le16(value >> 16 & 0xffff, &data) }

        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = [UInt8](entry.data).withUnsafeBufferPointer { Int(crc32(0, $0.baseAddress, uInt($0.count))) }
            let offset = body.count
            // version, flags (UTF-8 names), method, time, date (1980-01-01), crc, sizes, name length
            var common = Data()
            le16(20, &common); le16(0x0800, &common); le16(0, &common); le16(0, &common); le16(0x21, &common)
            le32(crc, &common); le32(entry.data.count, &common); le32(entry.data.count, &common)
            le16(name.count, &common); le16(0, &common)

            le32(0x04034b50, &body); body.append(common); body.append(name); body.append(entry.data)

            le32(0x02014b50, &directory); le16(20, &directory); directory.append(common)
            le16(0, &directory); le16(0, &directory); le16(0, &directory); le32(0, &directory)
            le32(offset, &directory); directory.append(name)
        }
        var end = Data()
        le32(0x06054b50, &end); le16(0, &end); le16(0, &end)
        le16(entries.count, &end); le16(entries.count, &end)
        le32(directory.count, &end); le32(body.count, &end); le16(0, &end)
        return body + directory + end
    }
}
