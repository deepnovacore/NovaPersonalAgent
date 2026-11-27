import Foundation

/// What a background task is for; stored in `URLSessionTask.taskDescription` so completion needs no in-memory state.
struct DownloadJob: Codable, Equatable {
    let key: String
    let url: String
    let partPath: String
    let expectedBytes: Int64

    var encoded: String { String(decoding: try! JSONEncoder().encode(self), as: UTF8.self) }
    static func decode(_ description: String?) -> DownloadJob? {
        description.flatMap { try? JSONDecoder().decode(DownloadJob.self, from: Data($0.utf8)) }
    }
    /// The same download: `key` only names it for progress and cancels.
    func isSameDownload(as other: DownloadJob) -> Bool {
        url == other.url && partPath == other.partPath && expectedBytes == other.expectedBytes
    }
}

/// A paused download's resume data together with the URL and size it belongs to, stored as one file so the parts
/// cannot come from different attempts.
struct ResumeRecord: Codable, Equatable {
    let url: String
    let expectedBytes: Int64
    let receivedBytes: Int64?
    let data: Data
}

/// The `.resume` record kept beside `partPath` while a download is paused.
struct DownloadSidecars {
    let partPath: String
    var resume: String { partPath + ".resume" }

    static func fileSize(_ path: String) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
    }

    func save(_ record: ResumeRecord) {
        guard let data = try? PropertyListEncoder().encode(record) else { return }
        try? data.write(to: URL(fileURLWithPath: resume), options: .atomic)
    }

    func record() -> ResumeRecord? {
        FileManager.default.contents(atPath: resume).flatMap { try? PropertyListDecoder().decode(ResumeRecord.self, from: $0) }
    }

    /// Resume data only counts when it was produced for the same URL and size; a mirror switch starts over.
    func resumeData(for job: DownloadJob) -> Data? {
        record().flatMap { $0.url == job.url && $0.expectedBytes == job.expectedBytes ? $0.data : nil }
    }

    func storedReceivedBytes() -> Int64? { record()?.receivedBytes }

    func clear() { try? FileManager.default.removeItem(atPath: resume) }

    /// Completed file size, else the paused byte count, else zero. In-flight progress is layered on by the caller.
    func receivedBytes() -> Int64 {
        Self.fileSize(partPath) ?? storedReceivedBytes() ?? 0
    }

    /// Moves a finished download at `location` into `partPath`. Only a task allowed to write `partPath` may call this.
    /// The response is checked before the destination is touched, and a complete file already there is kept.
    func publish(_ location: URL, expectedBytes: Int64, status: Int) -> LocalAiError? {
        guard status == 200 || status == 206 else { clear(); return LocalAiError("download_failed", "HTTP \(status)") }
        let size = Self.fileSize(location.path)
        guard size == expectedBytes else { clear(); return LocalAiError("size_mismatch", "Expected \(expectedBytes) bytes, got \(size ?? 0)") }
        clear()
        if Self.fileSize(partPath) == expectedBytes { return nil }
        let destination = URL(fileURLWithPath: partPath)
        do {
            if FileManager.default.fileExists(atPath: partPath) { _ = try FileManager.default.replaceItemAt(destination, withItemAt: location) }
            else { try FileManager.default.moveItem(at: location, to: destination) }
        } catch {
            return LocalAiError("download_failed", error.localizedDescription)
        }
        return nil
    }
}
