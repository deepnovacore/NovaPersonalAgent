import Foundation
import XCTest
@testable import NovaLocalAiCore

final class DownloadSidecarsTests: XCTestCase {
    private var work: URL!
    private var part: String { work.appendingPathComponent("model.onnx.part").path }

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("nova-sidecars-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: work) }

    private func temp(_ data: Data) throws -> URL {
        let url = work.appendingPathComponent("tmp-\(UUID().uuidString)")
        try data.write(to: url)
        return url
    }

    func testJobDescriptionAndIdentity() {
        let job = DownloadJob(key: "asr/encoder", url: "https://a.example/m.onnx", partPath: part, expectedBytes: 42)
        XCTAssertEqual(DownloadJob.decode(job.encoded), job)
        XCTAssertNil(DownloadJob.decode("not json"))
        XCTAssertNil(DownloadJob.decode(nil))
        XCTAssertTrue(job.isSameDownload(as: DownloadJob(key: "other", url: job.url, partPath: part, expectedBytes: 42)))
        XCTAssertFalse(job.isSameDownload(as: DownloadJob(key: job.key, url: "https://b.example/m.onnx", partPath: part, expectedBytes: 42)))
        XCTAssertFalse(job.isSameDownload(as: DownloadJob(key: job.key, url: job.url, partPath: part, expectedBytes: 43)))
    }

    func testResumeRecordIsOneFileBoundToItsUrlAndSize() throws {
        let job = DownloadJob(key: "k", url: "https://a.example/m.onnx", partPath: part, expectedBytes: 42)
        let sidecars = DownloadSidecars(partPath: part)
        XCTAssertEqual(sidecars.receivedBytes(), 0)
        XCTAssertNil(sidecars.resumeData(for: job))
        sidecars.save(ResumeRecord(url: job.url, expectedBytes: 42, receivedBytes: 17, data: Data("resume".utf8)))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), ["model.onnx.part.resume"])
        XCTAssertEqual(sidecars.receivedBytes(), 17)
        XCTAssertEqual(sidecars.resumeData(for: job), Data("resume".utf8))
        XCTAssertNil(sidecars.resumeData(for: DownloadJob(key: "k", url: "https://b.example/m.onnx", partPath: part, expectedBytes: 42)))
        XCTAssertNil(sidecars.resumeData(for: DownloadJob(key: "k", url: job.url, partPath: part, expectedBytes: 41)))
        // A mirror switch replaces the whole record: the new URL can never meet the old bytes.
        sidecars.save(ResumeRecord(url: "https://b.example/m.onnx", expectedBytes: 42, receivedBytes: nil, data: Data("other".utf8)))
        XCTAssertNil(sidecars.resumeData(for: job))
        XCTAssertNil(sidecars.storedReceivedBytes())
        try Data("garbage".utf8).write(to: URL(fileURLWithPath: sidecars.resume))
        XCTAssertNil(sidecars.record())
        try Data(count: 42).write(to: URL(fileURLWithPath: part))
        XCTAssertEqual(sidecars.receivedBytes(), 42)
        sidecars.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecars.resume))
    }

    func testPublishChecksTheDownloadBeforeTouchingTheDestination() throws {
        let sidecars = DownloadSidecars(partPath: part)
        let complete = Data(repeating: 1, count: 8)
        try complete.write(to: URL(fileURLWithPath: part)) // e.g. being hashed by Dart

        // A short body must not delete or replace the file in place.
        let short = try temp(Data(count: 3))
        XCTAssertEqual(sidecars.publish(short, expectedBytes: 8, status: 200)?.code, "size_mismatch")
        XCTAssertEqual(FileManager.default.contents(atPath: part), complete)
        // An error status neither.
        XCTAssertEqual(sidecars.publish(try temp(Data(count: 8)), expectedBytes: 8, status: 500)?.code, "download_failed")
        XCTAssertEqual(FileManager.default.contents(atPath: part), complete)
        // A complete file is never replaced, even by another complete one.
        let other = try temp(Data(repeating: 2, count: 8))
        XCTAssertNil(sidecars.publish(other, expectedBytes: 8, status: 200))
        XCTAssertEqual(FileManager.default.contents(atPath: part), complete)

        // A leftover of the wrong size is replaced; with nothing there the file is moved in. The record goes.
        try Data(count: 5).write(to: URL(fileURLWithPath: part))
        sidecars.save(ResumeRecord(url: "u", expectedBytes: 8, receivedBytes: 4, data: Data()))
        XCTAssertNil(sidecars.publish(try temp(Data(repeating: 3, count: 8)), expectedBytes: 8, status: 206))
        XCTAssertEqual(FileManager.default.contents(atPath: part), Data(repeating: 3, count: 8))
        XCTAssertNil(sidecars.record())
        try FileManager.default.removeItem(atPath: part)
        XCTAssertNil(sidecars.publish(try temp(Data(repeating: 4, count: 8)), expectedBytes: 8, status: 200))
        XCTAssertEqual(FileManager.default.contents(atPath: part), Data(repeating: 4, count: 8))
    }
}
