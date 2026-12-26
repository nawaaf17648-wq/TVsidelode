import Foundation
import zlib

/// Name and icon of an .ipk or .wgt, for the list of installed apps. Best effort: never fails.
struct AppMeta: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var icon: Data?

    private static let limit = 2 * 1024 * 1024

    static func read(_ url: URL) -> AppMeta {
        let fallback = url.deletingPathExtension().lastPathComponent
        var meta = AppMeta(id: fallback, name: fallback)
        if url.pathExtension.lowercased() == "wgt" { meta.readWGT(url) } else { meta.readIPK(url) }
        return meta
    }

    private static func find(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private mutating func readWGT(_ url: URL) {
        guard let package = try? Data(contentsOf: url, options: .mappedIfSafe),
              let config = try? Zip.read(package, where: { $0 == "config.xml" }).first else { return }
        let text = String(decoding: config.data, as: UTF8.self)
        if let found = Self.find("<tizen:application\\s[^>]*\\bid=\"([^\"]+)\"", in: text) { id = found }
        if let found = Self.find("<name(?:\\s[^>]*)?>([^<]+)</name>", in: text) {
            name = found.replacingOccurrences(of: "&amp;", with: "&")
        }
        if let path = Self.find("<icon\\s[^>]*\\bsrc=\"([^\"]+)\"", in: text) {
            icon = (try? Zip.read(package, where: { $0 == path }))?.first?.data
        }
    }

    private mutating func readIPK(_ url: URL) {
        var folder = ""
        var info: [String: Any]?
        Self.walk(url, wants: { $0.contains("applications/") && $0.hasSuffix("/appinfo.json") }) { path, data in
            folder = String(path[...(path.lastIndex(of: "/") ?? path.startIndex)])
            info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard let info else { return }
        if let found = info["id"] as? String { id = found }
        if let found = info["title"] as? String { name = found }
        guard var file = (info["largeIcon"] as? String) ?? (info["icon"] as? String) else { return }
        if file.hasPrefix("./") { file.removeFirst(2) }
        let wanted = folder + file
        var image: Data?
        Self.walk(url, wants: { $0 == wanted }) { _, data in image = data }
        icon = image
    }

    /// Streams data.tar.gz out of the ar archive and hands over the first wanted file.
    private static func walk(_ url: URL, wants: (String) -> Bool, found: (String, Data) -> Void) {
        guard let offset = dataOffset(url) else { return }
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        lseek(descriptor, off_t(offset), SEEK_SET)
        guard let stream = gzdopen(descriptor, "rb") else {
            close(descriptor)
            return
        }
        defer { gzclose(stream) }

        func read(_ count: Int) -> [UInt8]? {
            var buffer = [UInt8](repeating: 0, count: count)
            var done = 0
            while done < count {
                let got = buffer.withUnsafeMutableBytes { gzread(stream, $0.baseAddress! + done, UInt32(count - done)) }
                guard got > 0 else { return nil }
                done += Int(got)
            }
            return buffer
        }
        func text(_ bytes: [UInt8], _ from: Int, _ length: Int) -> String {
            String(decoding: bytes[from..<(from + length)].prefix { $0 != 0 }, as: UTF8.self)
        }

        var longName: String?
        while let header = read(512), header[0] != 0 {
            var name = text(header, 0, 100)
            let prefix = text(header, 345, 155)
            if text(header, 257, 6).hasPrefix("ustar") && !prefix.isEmpty { name = prefix + "/" + name }
            guard let size = Int(text(header, 124, 12).trimmingCharacters(in: .whitespaces), radix: 8),
                  size >= 0, size < 1 << 31 else { return }
            var padded = (size + 511) / 512 * 512
            let type = header[156]
            if type == UInt8(ascii: "L") && size > 0 && size <= 4096 {
                guard let raw = read(padded) else { return }
                longName = text(raw, 0, size)
                continue
            }
            if let longName { name = longName }
            longName = nil
            if name.hasPrefix("./") { name.removeFirst(2) }
            if (type == UInt8(ascii: "0") || type == 0) && size > 0 && size <= limit && wants(name) {
                guard let raw = read(padded) else { return }
                found(name, Data(raw.prefix(size)))
                return
            }
            while padded > 0 {
                let step = min(padded, 32 * 1024)
                guard read(step) != nil else { return }
                padded -= step
            }
        }
    }

    private static func dataOffset(_ url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var position = 8
        while true {
            guard (try? handle.seek(toOffset: UInt64(position))) != nil,
                  let header = try? handle.read(upToCount: 60), header.count == 60 else { return nil }
            let bytes = [UInt8](header)
            let name = String(decoding: bytes[0..<16], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            let sizeText = String(decoding: bytes[48..<58], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard let size = Int(sizeText), size >= 0 else { return nil }
            if name.hasPrefix("data.tar.gz") { return position + 60 }
            position += 60 + size + size % 2
        }
    }
}
