import Foundation

/// What a background task is for; stored in `URLSessionTask.taskDescription` so completion needs no in-memory state.
struct DownloadJob: Codable, Equatable {
    let key: String
    let url: String
    let partPath: String
    let expectedBytes: Int64
    /// Whether the task may use an expensive network (cellular, a personal hotspot). When false the system holds the
    /// task until a Wi-Fi-like path appears, and pauses it again whenever only an expensive one is left. Jobs
    /// stored before this field existed were all allowed to.
    let allowsExpensive: Bool

    init(key: String, url: String, partPath: String, expectedBytes: Int64, allowsExpensive: Bool = true) {
        self.key = key
        self.url = url
        self.partPath = partPath
        self.expectedBytes = expectedBytes
        self.allowsExpensive = allowsExpensive
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        key = try values.decode(String.self, forKey: .key)
        url = try values.decode(String.self, forKey: .url)
        partPath = try values.decode(String.self, forKey: .partPath)
        expectedBytes = try values.decode(Int64.self, forKey: .expectedBytes)
        allowsExpensive = try values.decodeIfPresent(Bool.self, forKey: .allowsExpensive) ?? true
    }

    /// The request a fresh task of this job starts with.
    var request: URLRequest? {
        guard let url = URL(string: url) else { return nil }
        var request = URLRequest(url: url)
        request.allowsExpensiveNetworkAccess = allowsExpensive
        return request
    }

    var encoded: String { String(decoding: try! JSONEncoder().encode(self), as: UTF8.self) }
    static func decode(_ description: String?) -> DownloadJob? {
        description.flatMap { try? JSONDecoder().decode(DownloadJob.self, from: Data($0.utf8)) }
    }
    /// The same download: `key` only names it for progress and cancels, and the network policy does not change which
    /// bytes arrive (a policy change pauses the task and starts it again, see `ModelDownloads.fetch`).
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
    /// The network policy of the task that produced `data`; nil in records from before policies, whose tasks were all
    /// allowed expensive networks.
    var allowsExpensive: Bool? = nil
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

    /// Resume data only counts when it was produced for the same URL and size; a mirror switch starts over. Data from
    /// a task under the other network policy is rewritten to this job's policy; when that fails the download starts
    /// over rather than resume under a policy the person did not choose.
    func resumeData(for job: DownloadJob) -> Data? {
        guard let record = record(), record.url == job.url, record.expectedBytes == job.expectedBytes else { return nil }
        if (record.allowsExpensive ?? true) == job.allowsExpensive { return record.data }
        return ResumeDataPolicy.applying(allowsExpensive: job.allowsExpensive, to: record.data)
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

/// Resume data carries the paused task's requests, and `downloadTask(withResumeData:)` takes no request of its own, so
/// a resumed task keeps the network policy it was first started with. This rewrites that policy inside the data.
enum ResumeDataPolicy {
    private static let requestKeys = ["NSURLSessionResumeCurrentRequest", "NSURLSessionResumeOriginalRequest"]

    /// `data` with every archived request set to `allowsExpensive`, or nil when the format is not understood.
    static func applying(allowsExpensive: Bool, to data: Data) -> Data? {
        // Resume data is a property list; recent systems wrap its dictionary in a keyed archive.
        guard let top = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let keyed = top["$archiver"] != nil
        let dictionary: [String: Any]
        if keyed {
            guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
            unarchiver.requiresSecureCoding = false
            defer { unarchiver.finishDecoding() }
            guard let root = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? [String: Any] else { return nil }
            dictionary = root
        } else {
            dictionary = top
        }
        var rewritten = dictionary
        var changed = false
        for key in requestKeys {
            guard let value = dictionary[key] else { continue }
            let request: NSURLRequest?
            switch value {
            case let archived as Data: request = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSURLRequest.self, from: archived)
            case let object as NSURLRequest: request = object
            default: request = nil
            }
            guard let mutable = request?.mutableCopy() as? NSMutableURLRequest else { return nil }
            mutable.allowsExpensiveNetworkAccess = allowsExpensive
            if value is Data {
                guard let archived = try? NSKeyedArchiver.archivedData(withRootObject: mutable, requiringSecureCoding: true) else { return nil }
                rewritten[key] = archived
            } else {
                rewritten[key] = mutable.copy()
            }
            changed = true
        }
        guard changed else { return nil }
        if keyed {
            return try? NSKeyedArchiver.archivedData(withRootObject: rewritten as NSDictionary, requiringSecureCoding: false)
        }
        return try? PropertyListSerialization.data(fromPropertyList: rewritten, format: .binary, options: 0)
    }
}
