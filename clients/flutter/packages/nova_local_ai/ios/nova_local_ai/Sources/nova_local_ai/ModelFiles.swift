import CryptoKit
import Foundation
import NovaBz2

/// Failure reported to Dart as `PlatformException(code, message)`.
struct LocalAiError: Error, Equatable {
    let code: String
    let message: String
    init(_ code: String, _ message: String) { self.code = code; self.message = message }
    static func archive(_ message: String) -> LocalAiError { LocalAiError("archive_invalid", message) }
}

enum ModelFiles {
    static func sha256(_ path: String) throws -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { throw LocalAiError("io_error", "Cannot open \(path)") }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Port of desktop `selectArchiveEntry`: strips the single top-level directory and applies the rules.
    static func selectArchiveEntry(_ name: String, _ rules: [String]) -> String? {
        let trimmed = name.hasPrefix("./") ? String(name.dropFirst(2)) : name
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let relative = parts.dropFirst().joined(separator: "/")
        if relative.isEmpty || parts.contains(where: { $0 == ".." || $0 == "." }) || name.hasPrefix("/") { return nil }
        for rule in rules {
            if rule == "*" { return relative }
            if rule.hasSuffix("/") ? relative.hasPrefix(rule) : relative == rule { return relative }
        }
        return nil
    }

    /// Streams a .tar.bz2 into `directory`, writing only regular files selected by `rules`. Returns written relative paths.
    static func extractTarBz2(_ archive: String, _ directory: String, _ rules: [String]) throws -> [String] {
        do { return try extract(archive, directory, rules) }
        catch let error as LocalAiError { throw error }
        catch { throw LocalAiError.archive(error.localizedDescription) }
    }

    /// What one extraction created below its root, so a failure can remove exactly that and nothing that pre-existed.
    private struct Created {
        var files: [String] = []
        var directories: [String] = []
        func remove(below rootFd: Int32) {
            for file in files.reversed() { unlinkat(rootFd, file, 0) }
            for directory in directories.reversed() { unlinkat(rootFd, directory, AT_REMOVEDIR) }
        }
    }

    private static func extract(_ archive: String, _ path: String, _ rules: [String]) throws -> [String] {
        var directory = path
        while directory.count > 1, directory.hasSuffix("/") { directory.removeLast() } // "link/" would follow the link
        // The Dart manager passes a staging directory it has just created, so a symlink there is never legitimate. Only
        // the last component is checked: its parents are the app's own container.
        var info = stat()
        let existed = lstat(directory, &info) == 0
        if !existed {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let rootFd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFd >= 0 else { throw LocalAiError.archive("Cannot open \(directory): \(String(cString: strerror(errno)))") }
        defer { close(rootFd) }
        var created = Created()
        do {
            let reader = TarReader(try Bz2Reader(path: archive))
            var written: [String] = []
            while let entry = try reader.next() {
                guard entry.isFile, let relative = selectArchiveEntry(entry.name, rules) else { try reader.skip(entry); continue }
                let fd = try create(relative, in: rootFd, &created)
                let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                written.append(relative)
                try reader.copy(entry) { try out.write(contentsOf: $0) }
                try out.close()
            }
            for rule in rules where rule != "*" && !rule.hasSuffix("/") && !written.contains(rule) {
                throw LocalAiError.archive("Archive is missing \(rule)")
            }
            if written.isEmpty { throw LocalAiError.archive("Archive is empty") }
            return written
        } catch {
            created.remove(below: rootFd)
            if !existed { rmdir(directory) }
            throw error
        }
    }

    /// Creates `relative` below `rootFd` without following symlinks: every parent is opened with `O_NOFOLLOW`, so a link
    /// planted inside the destination cannot redirect the write, and the file itself must not exist yet.
    private static func create(_ relative: String, in rootFd: Int32, _ created: inout Created) throws -> Int32 {
        var parts = relative.split(separator: "/").map(String.init)
        let name = parts.removeLast()
        var dir = rootFd
        defer { if dir != rootFd { close(dir) } }
        var path = ""
        for part in parts {
            path += path.isEmpty ? part : "/" + part
            var next = openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 && errno == ENOENT {
                if mkdirat(dir, part, 0o700) == 0 { created.directories.append(path) }
                else if errno != EEXIST { throw LocalAiError.archive("Cannot create \(relative): \(String(cString: strerror(errno)))") }
                next = openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard next >= 0 else { throw LocalAiError.archive("Unsafe path in archive: \(relative)") }
            if dir != rootFd { close(dir) }
            dir = next
        }
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LocalAiError.archive("Cannot create \(relative): \(String(cString: strerror(errno)))") }
        created.files.append(relative)
        return fd
    }

    static func freeDiskBytes(_ path: String) -> Int64? {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    static func physicalMemoryBytes() -> Int64 { Int64(ProcessInfo.processInfo.physicalMemory) }

    static func excludeFromBackup(_ path: String) throws {
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do { try url.setResourceValues(values) } catch { throw LocalAiError("io_error", error.localizedDescription) }
    }
}

/// Streaming libbz2 decoder; concatenated bzip2 streams (pbzip2) are decoded back to back.
final class Bz2Reader {
    private let file: FileHandle
    private let stream = UnsafeMutablePointer<bz_stream>.allocate(capacity: 1) // libbz2 checks the stream's address stays fixed
    private let input = UnsafeMutablePointer<CChar>.allocate(capacity: 1 << 16)
    private var fileEnded = false, finished = false, active = false

    init(path: String) throws {
        guard let file = FileHandle(forReadingAtPath: path) else { throw LocalAiError.archive("Cannot open archive") }
        self.file = file
        stream.initialize(to: bz_stream())
        try begin()
    }
    deinit {
        if active { BZ2_bzDecompressEnd(stream) }
        stream.deallocate(); input.deallocate(); try? file.close()
    }
    private func begin() throws {
        guard BZ2_bzDecompressInit(stream, 0, 0) == BZ_OK else { throw LocalAiError.archive("bzip2 init failed") }
        active = true
    }
    private func refill() throws {
        guard stream.pointee.avail_in == 0, !fileEnded else { return }
        let data = try file.read(upToCount: 1 << 16) ?? Data()
        if data.isEmpty { fileEnded = true; return }
        data.withUnsafeBytes { UnsafeMutableRawPointer(input).copyMemory(from: $0.baseAddress!, byteCount: data.count) }
        stream.pointee.next_in = input
        stream.pointee.avail_in = UInt32(data.count)
    }
    /// Fills `buffer` completely unless the archive ends; returns the byte count written.
    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        var filled = 0
        while filled < buffer.count, !finished {
            try refill()
            let before = filled
            stream.pointee.next_out = buffer.baseAddress!.advanced(by: filled).assumingMemoryBound(to: CChar.self)
            stream.pointee.avail_out = UInt32(buffer.count - filled)
            let status = BZ2_bzDecompress(stream)
            filled = buffer.count - Int(stream.pointee.avail_out)
            if status == BZ_STREAM_END {
                BZ2_bzDecompressEnd(stream); active = false
                try refill()
                if stream.pointee.avail_in == 0 && fileEnded { finished = true; break }
                let (next, left) = (stream.pointee.next_in, stream.pointee.avail_in)
                stream.pointee = bz_stream()
                try begin()
                stream.pointee.next_in = next; stream.pointee.avail_in = left
            } else if status != BZ_OK {
                throw LocalAiError.archive("Corrupt bzip2 data (\(status))")
            } else if filled == before && stream.pointee.avail_in == 0 && fileEnded {
                throw LocalAiError.archive("Truncated bzip2 data")
            }
        }
        return filled
    }
}

/// Minimal ustar/GNU/pax reader: yields headers; the caller must `copy` or `skip` each entry's data.
final class TarReader {
    struct Entry { let name: String; let size: Int; let isFile: Bool }
    /// Upper bound for GNU long-name and pax payloads, which are held in memory.
    static let maxMetadata = 1 << 20
    private let source: Bz2Reader
    private var block = [UInt8](repeating: 0, count: 512)
    init(_ source: Bz2Reader) { self.source = source }

    private func readBlock() throws -> Bool {
        let count = try block.withUnsafeMutableBytes { try source.read(into: $0) }
        if count == 0 { return false }
        guard count == 512 else { throw LocalAiError.archive("Truncated tar data") }
        return true
    }
    private func field(_ offset: Int, _ length: Int) -> String {
        let bytes = block[offset..<offset + length]
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
    /// A NUL-padded name field. Bytes after the terminating NUL would be invisible to the checks below, so they must be NUL.
    private func nameField(_ offset: Int, _ length: Int) throws -> String {
        let bytes = block[offset..<offset + length]
        guard bytes.drop(while: { $0 != 0 }).allSatisfy({ $0 == 0 }) else { throw LocalAiError.archive("NUL inside a tar entry name") }
        return field(offset, length)
    }
    /// C path calls stop at a NUL, so a name holding one (or any control character) could resolve to something other
    /// than what `selectArchiveEntry` checked. Every source of names passes here before that check.
    static func validName(_ name: String) throws -> String {
        guard !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
            throw LocalAiError.archive("Control character in tar entry name")
        }
        return name
    }
    private func number(_ offset: Int, _ length: Int) throws -> Int {
        if block[offset] & 0x80 != 0 { // GNU base-256; a set 0x40 bit means negative
            guard block[offset] & 0x40 == 0 else { throw LocalAiError.archive("Invalid tar header") }
            var value = Int(block[offset] & 0x3f)
            for byte in block[offset + 1..<offset + length] {
                let (shifted, overflow) = value.multipliedReportingOverflow(by: 256)
                guard !overflow else { throw LocalAiError.archive("Invalid tar header") }
                value = shifted | Int(byte)
            }
            return value
        }
        let text = field(offset, length).trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        if text.isEmpty { return 0 }
        guard let value = Int(text, radix: 8), value >= 0 else { throw LocalAiError.archive("Invalid tar header") }
        return value
    }
    /// Entry sizes must leave room for the 512-byte padding arithmetic.
    private static func size(_ value: Int?) throws -> Int {
        guard let value, value >= 0, value <= Int.max - 511 else { throw LocalAiError.archive("Invalid tar entry size") }
        return value
    }
    private func data(_ size: Int) throws -> Data {
        guard size <= Self.maxMetadata else { throw LocalAiError.archive("Tar metadata too large") }
        var result = Data()
        try copy(Entry(name: "", size: size, isFile: false)) { result.append($0) }
        return result
    }

    func next() throws -> Entry? {
        var longName: String?, paxPath: String?, paxSize: Int?
        while true {
            guard try readBlock() else { return nil }
            if block.allSatisfy({ $0 == 0 }) { return nil }
            let stored = try number(148, 8)
            let sum = block.enumerated().reduce(0) { $0 + (148..<156 ~= $1.offset ? 32 : Int($1.element)) }
            guard sum == stored else { throw LocalAiError.archive("Tar checksum mismatch") }
            let type = block[156], size = try Self.size(try number(124, 12))
            switch type {
            case UInt8(ascii: "L"):
                // NUL-terminated (and padded); a NUL before the last non-NUL byte would hide the rest of the name.
                var payload = [UInt8](try data(size))
                while payload.last == 0 { payload.removeLast() }
                guard !payload.contains(0) else { throw LocalAiError.archive("NUL inside a tar entry name") }
                longName = try Self.validName(String(decoding: payload, as: UTF8.self))
                continue
            case UInt8(ascii: "x"):
                let records = Self.pax(try data(size))
                paxPath = try records["path"].map(Self.validName) ?? paxPath
                if let text = records["size"] { paxSize = try Self.size(Int(text)) }
                continue
            default: break
            }
            var name: String
            if let long = paxPath ?? longName { name = long }
            else {
                name = try nameField(0, 100)
                if block[257..<263].elementsEqual("ustar\0".utf8), case let prefix = try nameField(345, 155), !prefix.isEmpty { name = prefix + "/" + name }
                name = try Self.validName(name)
            }
            let isFile = type == UInt8(ascii: "0") || (type == 0 && !name.hasSuffix("/"))
            return Entry(name: name, size: paxSize ?? size, isFile: isFile)
        }
    }

    func copy(_ entry: Entry, _ sink: (Data) throws -> Void) throws {
        var remaining = try Self.size(entry.size)
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while remaining > 0 {
            let want = min(buffer.count, (remaining + 511) / 512 * 512)
            let got = try buffer.withUnsafeMutableBytes { try source.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[0..<want])) }
            guard got == want else { throw LocalAiError.archive("Truncated tar data") }
            let used = min(got, remaining)
            try sink(Data(buffer[0..<used]))
            remaining -= used
        }
    }
    func skip(_ entry: Entry) throws { try copy(entry) { _ in } }

    static func pax(_ data: Data) -> [String: String] {
        var records: [String: String] = [:], rest = [UInt8](data)[...]
        // Each record is "<decimal byte length> key=value\n".
        while let space = rest.firstIndex(of: 0x20), let length = Int(String(decoding: rest[..<space], as: UTF8.self)),
              length > space - rest.startIndex + 1, rest.count >= length {
            let body = rest[(space + 1)..<(rest.startIndex + length - 1)]
            if let eq = body.firstIndex(of: 0x3d) {
                records[String(decoding: body[..<eq], as: UTF8.self)] = String(decoding: body[(eq + 1)...], as: UTF8.self)
            }
            rest = rest.dropFirst(length)
        }
        return records
    }
}
