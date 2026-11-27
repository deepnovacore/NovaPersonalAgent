import CryptoKit
import Foundation
import XCTest
@testable import NovaLocalAiCore

final class ModelFilesTests: XCTestCase {
    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("nova-local-ai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: work) }

    private func write(_ relative: String, _ contents: Data) throws {
        let url = work.appendingPathComponent("src/" + relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url)
    }
    private func tar(_ name: String, _ args: [String], format: String? = nil) throws -> String {
        let archive = work.appendingPathComponent(name).path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-cjf", archive] + (format.map { ["--format", $0] } ?? []) + ["-C", work.appendingPathComponent("src").path] + args
        process.environment = ["COPYFILE_DISABLE": "1"]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archive
    }
    private func destination() throws -> String {
        let url = work.appendingPathComponent("out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }
    private func extractError(_ archive: String, _ directory: String, _ rules: [String]) -> LocalAiError? {
        XCTAssertThrowsError(try ModelFiles.extractTarBz2(archive, directory, rules))
        do { _ = try ModelFiles.extractTarBz2(archive, directory, rules); return nil } catch { return error as? LocalAiError }
    }

    func testSelectArchiveEntryMatchesDesktop() {
        let s = ModelFiles.selectArchiveEntry
        XCTAssertEqual(s("model/encoder.onnx", ["encoder.onnx"]), "encoder.onnx")
        XCTAssertEqual(s("./model/encoder.onnx", ["*"]), "encoder.onnx")
        XCTAssertEqual(s("model/test_wavs/0.wav", ["test_wavs/"]), "test_wavs/0.wav")
        XCTAssertNil(s("model/test_wavs/0.wav", ["test_wavs"]))
        XCTAssertNil(s("model/other.txt", ["encoder.onnx", "dir/"]))
        XCTAssertNil(s("model", ["*"]))
        XCTAssertNil(s("model/", ["*"]))
        XCTAssertNil(s("model/../escape", ["*"]))
        XCTAssertNil(s("model/./x", ["*"]))
        XCTAssertNil(s("/abs/file", ["*"]))
        XCTAssertEqual(s("model//a//b", ["a/b"]), "a/b")
    }

    func testExtractsSelectedFilesWithPermissions() throws {
        try write("m/tokens.txt", Data("hello".utf8))
        try write("m/encoder.onnx", Data(repeating: 7, count: 300_000))
        try write("m/test_wavs/0.wav", Data("wav".utf8))
        try write("m/README.md", Data("skip".utf8))
        try FileManager.default.createSymbolicLink(atPath: work.appendingPathComponent("src/m/link").path, withDestinationPath: "tokens.txt")
        let archive = try tar("a.tar.bz2", ["m"])
        let out = try destination()
        let written = try ModelFiles.extractTarBz2(archive, out, ["tokens.txt", "encoder.onnx", "test_wavs/"])
        XCTAssertEqual(Set(written), ["tokens.txt", "encoder.onnx", "test_wavs/0.wav"])
        XCTAssertEqual(FileManager.default.contents(atPath: out + "/encoder.onnx"), Data(repeating: 7, count: 300_000))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out + "/README.md"))
        let attrs = try FileManager.default.attributesOfItem(atPath: out + "/tokens.txt")
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: out + "/test_wavs")
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testSymlinksAreSkippedEvenWhenRequested() throws {
        try write("m/tokens.txt", Data("hello".utf8))
        try FileManager.default.createSymbolicLink(atPath: work.appendingPathComponent("src/m/link").path, withDestinationPath: "tokens.txt")
        let archive = try tar("s.tar.bz2", ["m"])
        XCTAssertEqual(try ModelFiles.extractTarBz2(archive, try destination(), ["*"]), ["tokens.txt"])
        XCTAssertEqual(extractError(archive, try destination(), ["link"])?.code, "archive_invalid")
    }

    func testLongNamesInPaxAndGnuFormats() throws {
        let deep = String(repeating: "d", count: 120)
        let cases = [("pax", deep + "/" + String(repeating: "f", count: 130) + ".bin"),
                     ("gnutar", deep + "/" + String(repeating: "g", count: 130) + ".bin"),
                     ("ustar", deep + "/prefix-split.bin")] // ustar stores the directory in the prefix field
        for (format, long) in cases {
            try? FileManager.default.removeItem(at: work.appendingPathComponent("src"))
            try write("m/" + long, Data(format.utf8))
            let archive = try tar("\(format).tar.bz2", ["m/" + long], format: format) // file only: ustar cannot hold the long directory entry
            let out = try destination()
            XCTAssertEqual(try ModelFiles.extractTarBz2(archive, out, ["*"]), [long], format)
            XCTAssertEqual(FileManager.default.contents(atPath: out + "/" + long), Data(format.utf8), format)
        }
    }

    func testRefusesOverwriteMissingRulesEmptyAndCorruptArchives() throws {
        try write("m/tokens.txt", Data("hello".utf8))
        let archive = try tar("o.tar.bz2", ["m"])
        let out = try destination()
        try Data("old".utf8).write(to: URL(fileURLWithPath: out + "/tokens.txt"))
        XCTAssertEqual(extractError(archive, out, ["*"])?.code, "archive_invalid")
        XCTAssertEqual(FileManager.default.contents(atPath: out + "/tokens.txt"), Data("old".utf8))
        XCTAssertEqual(extractError(archive, try destination(), ["tokens.txt", "missing.onnx"])?.code, "archive_invalid")
        XCTAssertEqual(extractError(archive, try destination(), ["nothing/"])?.code, "archive_invalid")

        var bytes = try Data(contentsOf: URL(fileURLWithPath: archive))
        let truncated = work.appendingPathComponent("t.tar.bz2")
        try bytes.prefix(bytes.count / 2).write(to: truncated)
        XCTAssertEqual(extractError(truncated.path, try destination(), ["*"])?.code, "archive_invalid")
        bytes[bytes.count / 2] ^= 0xff
        let corrupt = work.appendingPathComponent("c.tar.bz2")
        try bytes.write(to: corrupt)
        XCTAssertEqual(extractError(corrupt.path, try destination(), ["*"])?.code, "archive_invalid")
        XCTAssertEqual(extractError(work.appendingPathComponent("absent").path, try destination(), ["*"])?.code, "archive_invalid")
    }

    func testConcatenatedBzip2Streams() throws {
        try write("m/a.txt", Data(repeating: 1, count: 2000))
        let archive = try tar("x.tar.bz2", ["m"])
        // Re-encode the tar as two bzip2 members, the way pbzip2 writes large archives.
        let raw = work.appendingPathComponent("x.tar")
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/bzip2")
        unzip.arguments = ["-dc", archive]
        let pipe = Pipe(); unzip.standardOutput = pipe
        try unzip.run()
        let tarData = pipe.fileHandleForReading.readDataToEndOfFile(); unzip.waitUntilExit()
        try tarData.write(to: raw)
        var joined = Data()
        for part in [tarData.prefix(1024), tarData.dropFirst(1024)] {
            let file = work.appendingPathComponent("part-\(joined.count)")
            try Data(part).write(to: file)
            let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/bzip2"); zip.arguments = ["-c", file.path]
            let out = Pipe(); zip.standardOutput = out
            try zip.run(); joined.append(out.fileHandleForReading.readDataToEndOfFile()); zip.waitUntilExit()
        }
        let multi = work.appendingPathComponent("multi.tar.bz2")
        try joined.write(to: multi)
        let out = try destination()
        XCTAssertEqual(try ModelFiles.extractTarBz2(multi.path, out, ["a.txt"]), ["a.txt"])
        XCTAssertEqual(FileManager.default.contents(atPath: out + "/a.txt"), Data(repeating: 1, count: 2000))
    }

    /// One 512-byte ustar header; `size` is written verbatim into the 12-byte size field.
    private func header(_ name: String, type: UInt8, size: [UInt8]) -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 512)
        block.replaceSubrange(0..<name.utf8.count, with: name.utf8)
        block.replaceSubrange(100..<108, with: Array("0000644\0".utf8))
        block.replaceSubrange(124..<136, with: size)
        block[156] = type
        block.replaceSubrange(257..<263, with: Array("ustar\0".utf8))
        block.replaceSubrange(148..<156, with: [UInt8](repeating: 32, count: 8))
        let sum = block.reduce(0) { $0 + Int($1) }
        block.replaceSubrange(148..<156, with: Array(String(format: "%06o\0 ", sum).utf8))
        return block
    }
    private func octal(_ value: Int) -> [UInt8] { Array(String(format: "%011o\0", value).utf8) }
    private func bzip(_ name: String, _ tar: [UInt8]) throws -> String {
        let raw = work.appendingPathComponent(name + ".tar")
        try Data(tar + [UInt8](repeating: 0, count: 1024)).write(to: raw)
        let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/bzip2"); zip.arguments = ["-kf", raw.path]
        try zip.run(); zip.waitUntilExit()
        return raw.path + ".bz2"
    }

    func testOversizedMetadataIsRejectedBeforeBuffering() throws {
        let tooBig = TarReader.maxMetadata + 1
        for type: UInt8 in [76, 120] { // "L", "x"
            // The payload is absent: the reader must refuse on the size alone rather than try to buffer it.
            let archive = try bzip("meta-\(type)", header("././@LongLink", type: type, size: octal(tooBig)))
            XCTAssertEqual(extractError(archive, try destination(), ["*"])?.code, "archive_invalid", "\(type)")
        }
    }

    func testAbsurdSizeFieldsAreRejectedWithoutTrapping() throws {
        let sizes: [[UInt8]] = [[0x80] + [UInt8](repeating: 0xff, count: 11), // base-256 beyond Int
                                [UInt8](repeating: 0xff, count: 12),          // base-256 negative
                                [0x80] + [UInt8](repeating: 0, count: 3) + [0x7f] + [UInt8](repeating: 0xff, count: 7), // Int.max
                                Array("-0000000001\0".utf8)]
        for (index, size) in sizes.enumerated() {
            let archive = try bzip("size-\(index)", header("m/a.bin", type: UInt8(ascii: "0"), size: size))
            XCTAssertEqual(extractError(archive, try destination(), ["*"])?.code, "archive_invalid", "\(index)")
        }
        let pax = Array("29 size=99999999999999999999\n".utf8)
        var tar = header("m/PaxHeader", type: UInt8(ascii: "x"), size: octal(pax.count)) + pax
        tar += [UInt8](repeating: 0, count: 512 - pax.count) + header("m/a.bin", type: UInt8(ascii: "0"), size: octal(0))
        XCTAssertEqual(extractError(try bzip("pax-size", tar), try destination(), ["*"])?.code, "archive_invalid")
    }

    func testSymlinkedParentInsideDestinationIsRefused() throws {
        try write("m/sub/x.txt", Data("payload".utf8))
        let archive = try tar("l.tar.bz2", ["m"])
        let out = try destination()
        let outside = work.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: out + "/sub", withDestinationPath: outside.path)
        XCTAssertEqual(extractError(archive, out, ["*"])?.code, "archive_invalid")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }

    func testPaxRecords() {
        let body = "29 path=dir/a-long-file-name\n13 size=4096\n"
        XCTAssertEqual(TarReader.pax(Data(body.utf8)), ["path": "dir/a-long-file-name", "size": "4096"])
        XCTAssertEqual(TarReader.pax(Data("garbage".utf8)), [:])
    }

    func testSha256StreamsLowercaseHex() throws {
        let file = work.appendingPathComponent("blob")
        let data = Data((0..<3_000_000).map { UInt8($0 % 251) })
        try data.write(to: file)
        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try ModelFiles.sha256(file.path), expected)
        let empty = work.appendingPathComponent("empty")
        try Data().write(to: empty)
        XCTAssertEqual(try ModelFiles.sha256(empty.path), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertThrowsError(try ModelFiles.sha256(work.appendingPathComponent("absent").path)) { XCTAssertEqual(($0 as? LocalAiError)?.code, "io_error") }
    }

    func testDiskMemoryAndBackupFlag() throws {
        XCTAssertGreaterThan(ModelFiles.freeDiskBytes(work.appendingPathComponent("not/yet/created").path) ?? 0, 0)
        XCTAssertGreaterThan(ModelFiles.physicalMemoryBytes(), 0)
        try ModelFiles.excludeFromBackup(work.path)
        XCTAssertEqual(try work.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    // MARK: Containment (names, root, partial output)

    private func entry(_ name: String, _ data: [UInt8], type: UInt8 = UInt8(ascii: "0")) -> [UInt8] {
        header(name, type: type, size: octal(data.count)) + data + [UInt8](repeating: 0, count: (512 - data.count % 512) % 512)
    }
    private func paxRecord(_ key: String, _ value: [UInt8]) -> [UInt8] {
        let body = [UInt8](" \(key)=".utf8) + value + [0x0a]
        var length = body.count + 1
        while String(length).count + body.count != length { length += 1 }
        return [UInt8](String(length).utf8) + body
    }
    private func tree(_ directory: String) -> [String] {
        (FileManager.default.enumerator(atPath: directory)?.allObjects as? [String] ?? []).sorted()
    }

    func testNamesWithNulOrControlCharactersAreRefusedFromEverySource() throws {
        let payload = [UInt8]("data".utf8)
        let nulName = [UInt8]("m/a.bin\0/../../x".utf8)
        let cases: [(String, [UInt8])] = [
            ("ustar-name", entry("m/a.bin\0/../../x", payload)),
            ("ustar-prefix", { () -> [UInt8] in
                var block = entry("a.bin", payload)
                block.replaceSubrange(345..<351, with: Array("m\0evil".utf8.prefix(6)))
                block.replaceSubrange(148..<156, with: [UInt8](repeating: 32, count: 8))
                let sum = block[0..<512].reduce(0) { $0 + Int($1) }
                block.replaceSubrange(148..<156, with: Array(String(format: "%06o\0 ", sum).utf8))
                return block
            }()),
            ("gnu-long-name", entry("././@LongLink", nulName + [0], type: UInt8(ascii: "L")) + entry("m/placeholder.bin", payload)),
            ("pax-path", entry("m/PaxHeader", paxRecord("path", [UInt8]("m/a\0b.bin".utf8)), type: UInt8(ascii: "x")) + entry("m/placeholder.bin", payload)),
            ("pax-control", entry("m/PaxHeader", paxRecord("path", [UInt8]("m/a\nb.bin".utf8)), type: UInt8(ascii: "x")) + entry("m/placeholder.bin", payload)),
        ]
        for (label, tar) in cases {
            let out = try destination()
            XCTAssertEqual(extractError(try bzip(label, tar), out, ["*"])?.code, "archive_invalid", label)
            XCTAssertEqual(tree(out), [], label)
        }
        // The same layouts with clean names extract, so the refusals above are about the names alone.
        let clean = entry("m/PaxHeader", paxRecord("path", [UInt8]("m/ok.bin".utf8)), type: UInt8(ascii: "x")) + entry("m/placeholder.bin", payload)
            + entry("././@LongLink", [UInt8]("m/long.bin".utf8) + [0, 0], type: UInt8(ascii: "L")) + entry("m/placeholder2.bin", payload)
        XCTAssertEqual(try ModelFiles.extractTarBz2(try bzip("clean", clean), try destination(), ["*"]), ["ok.bin", "long.bin"])
    }

    func testSymlinkedRootIsRefused() throws {
        try write("m/tokens.txt", Data("hello".utf8))
        let archive = try tar("r.tar.bz2", ["m"])
        let real = try destination()
        let link = work.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        XCTAssertEqual(extractError(archive, link, ["*"])?.code, "archive_invalid")
        XCTAssertEqual(extractError(archive, link + "/", ["*"])?.code, "archive_invalid")
        XCTAssertEqual(tree(real), [])
    }

    func testFailedExtractionRemovesOnlyWhatItCreated() throws {
        let out = try destination()
        try FileManager.default.createDirectory(atPath: out + "/sub", withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: URL(fileURLWithPath: out + "/sub/keep.txt"))
        // Two files land, then the archive ends inside the third (in a directory that already existed).
        let tar = entry("m/a.txt", [UInt8]("aaaaa".utf8)) + entry("m/new/deep/c.txt", [UInt8]("ccc".utf8))
            + header("m/sub/b.txt", type: UInt8(ascii: "0"), size: octal(100_000))
        XCTAssertEqual(extractError(try bzip("midway", tar), out, ["*"])?.code, "archive_invalid")
        XCTAssertEqual(tree(out), ["sub", "sub/keep.txt"])
        // A rule that is missing at the end also leaves nothing behind.
        let complete = try bzip("complete", entry("m/a.txt", [UInt8]("aaaaa".utf8)) + entry("m/new/c.txt", [UInt8]("c".utf8)))
        XCTAssertEqual(extractError(complete, out, ["a.txt", "missing.onnx"])?.code, "archive_invalid")
        XCTAssertEqual(tree(out), ["sub", "sub/keep.txt"])
        // A destination this call had to create goes too.
        let fresh = work.appendingPathComponent("fresh-\(UUID().uuidString)").path
        XCTAssertEqual(extractError(try bzip("midway2", tar), fresh, ["*"])?.code, "archive_invalid")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh))
    }
}
