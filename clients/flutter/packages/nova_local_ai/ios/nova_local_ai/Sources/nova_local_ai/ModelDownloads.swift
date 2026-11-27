import Foundation

/// Which task answers the pending `fetch` waiters of each partPath, and which tasks may still write `partPath` and its
/// `.resume` record. The first `fetch` of a path opens a generation, and only that generation's discovery may claim a
/// task for it. A task this process claimed, cancelled or passed over is retired once it stops owning a fetch: its later
/// callbacks are stale and may neither answer waiters nor touch files. A task nobody here has seen (restored by a cold
/// relaunch) is unclaimed and may still publish its own file.
struct DownloadLedger {
    typealias Completion = (LocalAiError?) -> Void
    enum Role { case owner, unclaimed, stale }
    private struct Pending { let job: DownloadJob; let generation: Int; var owner: Int?; var waiters: [Completion] }
    private var pending: [String: Pending] = [:]
    private var lastGeneration = 0
    private var cancelling: Set<Int> = [] // tasks cancelled by producing resume data and not yet settled
    private var retired: Set<Int> = [] // task identifiers are unique within the session: a few integers per process

    /// Queues a waiter. For the first one it returns the new generation, whose discovery must find or start a task.
    mutating func wait(_ job: DownloadJob, _ completion: @escaping Completion) -> Int? {
        if pending[job.partPath] != nil { pending[job.partPath]!.waiters.append(completion); return nil }
        lastGeneration += 1
        pending[job.partPath] = Pending(job: job, generation: lastGeneration, owner: nil, waiters: [completion])
        return lastGeneration
    }
    func isPending(_ partPath: String) -> Bool { pending[partPath] != nil }
    func generation(_ partPath: String) -> Int? { pending[partPath]?.generation }
    func owner(_ partPath: String) -> Int? { pending[partPath]?.owner }
    /// Generation `generation` is still pending and has no task yet.
    func awaitsTask(_ partPath: String, generation: Int) -> Bool {
        pending[partPath].map { $0.generation == generation && $0.owner == nil } ?? false
    }
    @discardableResult
    mutating func claim(_ partPath: String, generation: Int, task: Int) -> Bool {
        guard awaitsTask(partPath, generation: generation), !retired.contains(task) else { return false }
        pending[partPath]!.owner = task
        return true
    }
    /// May a callback of `task`, which downloads `job`, write `job.partPath` or its record?
    func role(of task: Int, _ job: DownloadJob) -> Role {
        if retired.contains(task) { return .stale }
        guard let current = pending[job.partPath] else { return .unclaimed }
        if current.owner == task { return .owner }
        return current.owner == nil && current.job.isSameDownload(as: job) ? .unclaimed : .stale
    }
    func isRetired(_ task: Int) -> Bool { retired.contains(task) }
    mutating func retire(_ task: Int) { retired.insert(task) }

    /// Removes and returns the waiters if `task` owns them.
    mutating func settle(_ partPath: String, task: Int) -> [Completion] {
        guard pending[partPath]?.owner == task else { return [] }
        return settleAll(partPath)
    }
    /// Removes and returns the waiters whatever task owns them (no task to wait for, or it cannot start).
    mutating func settleAll(_ partPath: String) -> [Completion] {
        guard let removed = pending.removeValue(forKey: partPath) else { return [] }
        if let owner = removed.owner { retired.insert(owner) }
        return removed.waiters
    }

    mutating func cancelling(task: Int) { cancelling.insert(task) }
    func isCancelling(task: Int) -> Bool { cancelling.contains(task) }
    /// `cancel(byProducingResumeData:)`'s handler: always settles, after the caller saved the resume data.
    mutating func resumeDataArrived(_ partPath: String, task: Int) -> [Completion] {
        cancelling.remove(task)
        retired.insert(task) // after settling: a cancelled task never serves a fetch again
        return settle(partPath, task: task)
    }
    /// `didCompleteWithError`, also for success. A cancel that is still waiting for its resume data is left to
    /// `resumeDataArrived` unless the error already carried (and the caller saved) that data. The two callbacks settle
    /// once in total because settling removes the waiters. A completed task is retired, so a discovery whose snapshot
    /// still showed it running cannot adopt it (it would never answer).
    mutating func completed(_ partPath: String, task: Int, cancelled: Bool, savedResumeData: Bool) -> [Completion] {
        if cancelled && cancelling.contains(task) && !savedResumeData { return [] }
        cancelling.remove(task)
        retired.insert(task)
        return settle(partPath, task: task)
    }
}


/// The process's one background URLSession of download tasks. Everything, including delegate callbacks, runs on the
/// main queue. It exists before any Flutter engine so a cold background wake can deliver events (see
/// `NovaLocalAiPlugin.handleBackgroundSession`); a finished file is moved into place from `taskDescription` alone.
/// Waiters live only in memory: they survive suspension, and after a cold relaunch the finished `.part` file is
/// picked up by the next `fetch` fast path.
final class ModelDownloads: NSObject, URLSessionDownloadDelegate {
    static let identifier = "com.nova.novaMobile.local-models.v1"
    static let shared = ModelDownloads()
    typealias Completion = DownloadLedger.Completion

    private var progressObservers: [String: (String, Int64) -> Void] = [:] // one per listening plugin instance
    private var backgroundCompletions: [() -> Void] = []
    private var ledger = DownloadLedger() // by partPath
    private var keys: [String: String] = [:] // key -> partPath, for cancels before the task exists
    private var written: [String: Int64] = [:] // partPath -> bytes on disk so far, including resumed bytes
    private var lastEmit: [String: TimeInterval] = [:]
    private var live: [String: URLSessionTask] = [:] // key -> task started here; getAllTasks snapshots can predate it
    private var outcomes: [Int: LocalAiError?] = [:] // taskIdentifier -> result decided in didFinishDownloadingTo

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsCellularAccess = true // each task's request decides whether an expensive network may be used
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    /// Adds (or with nil removes) the progress observer of one plugin instance.
    func observeProgress(_ token: String, _ observer: ((String, Int64) -> Void)?) { progressObservers[token] = observer }

    /// Recreates the session so pending background events reach this delegate; every `completion` handed over before
    /// the events are done runs once then.
    func reconnect(_ completion: @escaping () -> Void) {
        backgroundCompletions.append(completion)
        _ = session
    }

    func fetch(_ job: DownloadJob, _ completion: @escaping Completion) {
        if DownloadSidecars.fileSize(job.partPath) == job.expectedBytes {
            completion(nil)
            if !ledger.isPending(job.partPath) { retireStrays(job.partPath) }
            return
        }
        keys[job.key] = job.partPath
        guard let generation = ledger.wait(job, completion) else { return }
        session.getAllTasks { tasks in
            DispatchQueue.main.async { self.start(job, generation, existing: tasks) }
        }
    }

    private func isActive(_ task: URLSessionTask) -> Bool { task.state == .running || task.state == .suspended }

    private func start(_ job: DownloadJob, _ generation: Int, existing tasks: [URLSessionTask]) {
        // Cancelled meanwhile (a later fetch of the path opened another generation), or already served.
        guard ledger.awaitsTask(job.partPath, generation: generation) else { return }
        // A task from before a relaunch may have finished after the fetch fast path looked.
        if DownloadSidecars.fileSize(job.partPath) == job.expectedBytes { finish(job.partPath, ledger.settleAll(job.partPath), nil); return }
        // Adopt one restored task of exactly this download; every other task for the path is passed over for good.
        var adopted: URLSessionTask?
        var repolicy: URLSessionDownloadTask? // the same download under the other network policy
        for task in tasks {
            guard let other = DownloadJob.decode(task.taskDescription), other.partPath == job.partPath else { continue }
            let id = task.taskIdentifier
            if ledger.isCancelling(task: id) { continue } // a pause on its way out; its resume data is still welcome
            if adopted == nil, repolicy == nil, other.isSameDownload(as: job), isActive(task), !ledger.isRetired(id) {
                if other.allowsExpensive == job.allowsExpensive { adopted = task; continue }
                if let download = task as? URLSessionDownloadTask { repolicy = download; continue }
            }
            ledger.retire(id)
            if isActive(task) { task.cancel() }
        }
        if let download = repolicy, let other = DownloadJob.decode(download.taskDescription) {
            // A task's policy is fixed once it runs: pause it, keeping its bytes, then start again under this policy.
            let id = download.taskIdentifier
            ledger.cancelling(task: id)
            download.cancel { data in
                DispatchQueue.main.async {
                    if let data, self.ledger.role(of: id, other) != .stale { self.persist(other, data) }
                    _ = self.ledger.resumeDataArrived(job.partPath, task: id) // it owned no fetch: answers nobody
                    self.start(job, generation, existing: [])
                }
            }
            return
        }
        if let task = adopted {
            ledger.claim(job.partPath, generation: generation, task: task.taskIdentifier)
            if task.state == .suspended { task.resume() }
            return
        }
        guard let request = job.request else { finish(job.partPath, ledger.settleAll(job.partPath), LocalAiError("download_failed", "Invalid URL")); return }
        let task = DownloadSidecars(partPath: job.partPath).resumeData(for: job).map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: request)
        task.taskDescription = job.encoded
        task.countOfBytesClientExpectsToReceive = job.expectedBytes
        ledger.claim(job.partPath, generation: generation, task: task.taskIdentifier)
        live[job.key] = task
        task.resume()
    }

    /// `partPath` is complete and no fetch waits for it: tasks nobody claimed may no longer write it.
    private func retireStrays(_ partPath: String) {
        session.getAllTasks { tasks in
            DispatchQueue.main.async {
                guard !self.ledger.isPending(partPath) else { return } // a newer fetch's discovery decides instead
                for task in tasks where DownloadJob.decode(task.taskDescription)?.partPath == partPath && !self.ledger.isCancelling(task: task.taskIdentifier) {
                    self.ledger.retire(task.taskIdentifier)
                    if self.isActive(task) { task.cancel() }
                }
            }
        }
    }

    func cancel(key: String, _ done: @escaping () -> Void) {
        // The fetch this cancel is for. A fetch still discovering has no task to save resume data from: answer it now,
        // so its discovery is stale and a fetch arriving after this cancel opens a generation of its own.
        let partPath = keys[key]
        let target = partPath.flatMap { ledger.generation($0) }
        if let partPath, let target, ledger.awaitsTask(partPath, generation: target) {
            finish(partPath, ledger.settleAll(partPath), Self.cancelled)
        }
        session.getAllTasks { tasks in
            DispatchQueue.main.async {
                let candidates = tasks + (self.live[key].map { task in tasks.contains { $0 === task } ? [] : [task] } ?? [])
                let matches = candidates.compactMap { task -> (URLSessionTask, DownloadJob)? in
                    guard let job = DownloadJob.decode(task.taskDescription), job.key == key, self.isActive(task) else { return nil }
                    // A task that serves a fetch issued after this cancel is not this cancel's business.
                    if self.ledger.owner(job.partPath) == task.taskIdentifier && self.ledger.generation(job.partPath) != target { return nil }
                    return (task, job)
                }
                guard !matches.isEmpty else {
                    // No task to wait for: one whose task already ended (its callbacks settle it otherwise).
                    if let partPath, let target, self.ledger.generation(partPath) == target { self.finish(partPath, self.ledger.settleAll(partPath), Self.cancelled) }
                    done(); return
                }
                let group = DispatchGroup()
                for (task, job) in matches {
                    let id = task.taskIdentifier
                    guard let download = task as? URLSessionDownloadTask else { task.cancel(); continue }
                    group.enter()
                    self.ledger.cancelling(task: id)
                    download.cancel { data in
                        DispatchQueue.main.async {
                            if self.ledger.role(of: id, job) != .stale {
                                if let data { self.persist(job, data) }
                                else if self.ledger.isCancelling(task: id) { DownloadSidecars(partPath: job.partPath).clear() }
                            }
                            self.finish(job.partPath, self.ledger.resumeDataArrived(job.partPath, task: id), Self.cancelled)
                            group.leave()
                        }
                    }
                }
                group.notify(queue: .main, execute: done)
            }
        }
    }

    func receivedBytes(_ partPath: String) -> Int64 {
        DownloadSidecars.fileSize(partPath) ?? written[partPath] ?? DownloadSidecars(partPath: partPath).storedReceivedBytes() ?? 0
    }

    private func persist(_ job: DownloadJob, _ data: Data) {
        let sidecars = DownloadSidecars(partPath: job.partPath)
        sidecars.save(ResumeRecord(url: job.url, expectedBytes: job.expectedBytes,
                                   receivedBytes: written[job.partPath] ?? sidecars.storedReceivedBytes(), data: data,
                                   allowsExpensive: job.allowsExpensive))
    }

    private static let cancelled = LocalAiError("cancelled", "Download cancelled")

    /// Answers waiters that the ledger just settled; stale callbacks settle nothing and change nothing here.
    private func finish(_ partPath: String, _ waiters: [Completion], _ error: LocalAiError?) {
        guard !waiters.isEmpty else { return }
        written.removeValue(forKey: partPath)
        keys = keys.filter { $0.value != partPath }
        waiters.forEach { $0(error) }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64, expectedTotalBytes: Int64) {
        if let job = DownloadJob.decode(downloadTask.taskDescription), ledger.role(of: downloadTask.taskIdentifier, job) != .stale { written[job.partPath] = fileOffset }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let job = DownloadJob.decode(downloadTask.taskDescription), ledger.role(of: downloadTask.taskIdentifier, job) != .stale else { return }
        written[job.partPath] = totalBytesWritten
        // Only the task that serves the pending fetch reports progress. Any other (restored but not adopted yet, paused,
        // replaced under another policy) keeps its count for the resume: its bytes are not the progress of what runs.
        let id = downloadTask.taskIdentifier
        guard ledger.owner(job.partPath) == id, !ledger.isCancelling(task: id) else { return }
        let now = Date.timeIntervalSinceReferenceDate
        guard now - (lastEmit[job.key] ?? 0) >= 0.2 else { return }
        lastEmit[job.key] = now
        progressObservers.values.forEach { $0(job.key, totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Ownership first: a stale task's file is left where URLSession put it (it deletes it after this returns).
        guard let job = DownloadJob.decode(downloadTask.taskDescription), ledger.role(of: downloadTask.taskIdentifier, job) != .stale else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        outcomes[downloadTask.taskIdentifier] = .some(DownloadSidecars(partPath: job.partPath).publish(location, expectedBytes: job.expectedBytes, status: status))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let job = DownloadJob.decode(task.taskDescription) else { return }
        let id = task.taskIdentifier
        lastEmit.removeValue(forKey: job.key)
        if live[job.key] === task { live.removeValue(forKey: job.key) }
        let decided = outcomes.removeValue(forKey: id)
        guard let error = error as NSError? else {
            return finish(job.partPath, ledger.completed(job.partPath, task: id, cancelled: false, savedResumeData: false),
                          decided ?? LocalAiError("download_failed", "Download finished without a file"))
        }
        let cancelled = error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
        let resumeData = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        if ledger.role(of: id, job) != .stale {
            if let resumeData { persist(job, resumeData) } else if !cancelled { DownloadSidecars(partPath: job.partPath).clear() }
        }
        let waiters = ledger.completed(job.partPath, task: id, cancelled: cancelled, savedResumeData: resumeData != nil)
        finish(job.partPath, waiters, decided ?? (cancelled ? Self.cancelled : LocalAiError("download_failed", error.localizedDescription)))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let completions = backgroundCompletions
        backgroundCompletions = []
        completions.forEach { $0() }
    }
}
