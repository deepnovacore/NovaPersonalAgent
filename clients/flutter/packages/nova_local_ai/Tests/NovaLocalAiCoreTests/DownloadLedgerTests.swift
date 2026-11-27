import XCTest
@testable import NovaLocalAiCore

/// Drives the bookkeeping `ModelDownloads` applies to each delegate callback, in the orders URLSession may deliver them.
final class DownloadLedgerTests: XCTestCase {
    private let part = "/models/a.part"
    private lazy var jobA = DownloadJob(key: "k", url: "https://a.example/m", partPath: part, expectedBytes: 10)
    private lazy var jobB = DownloadJob(key: "k", url: "https://b.example/m", partPath: part, expectedBytes: 10)
    private var ledger = DownloadLedger()
    private var answers: [String] = []

    private func waiter(_ name: String) -> DownloadLedger.Completion {
        { [unowned self] error in answers.append("\(name):\(error?.code ?? "ok")") }
    }
    private func answer(_ waiters: [DownloadLedger.Completion], _ error: LocalAiError?) { waiters.forEach { $0(error) } }
    private let cancelled = LocalAiError("cancelled", "Download cancelled")
    /// A first fetch of `job` that claims `task` (or stays in discovery when nil); returns its generation.
    @discardableResult
    private func fetch(_ job: DownloadJob, _ name: String, task: Int?) throws -> Int {
        let generation = try XCTUnwrap(ledger.wait(job, waiter(name)))
        if let task { XCTAssertTrue(ledger.claim(job.partPath, generation: generation, task: task)) }
        return generation
    }

    func testOldTaskCallbackAfterResumeCannotFailOrOverwriteTheReplacement() throws {
        try fetch(jobA, "first", task: 1)
        ledger.cancelling(task: 1)
        // The resume-data handler arrives first, saves (owner), and settles the cancel.
        XCTAssertEqual(ledger.role(of: 1, jobA), .owner)
        answer(ledger.resumeDataArrived(part, task: 1), cancelled)
        XCTAssertEqual(answers, ["first:cancelled"])

        try fetch(jobA, "second", task: nil)
        XCTAssertEqual(ledger.role(of: 1, jobA), .stale, "a settled task stays stale, even while the next fetch discovers")
        XCTAssertFalse(ledger.claim(part, generation: try XCTUnwrap(ledger.generation(part)), task: 1), "and cannot be adopted")
        ledger.claim(part, generation: try XCTUnwrap(ledger.generation(part)), task: 2)
        // The old task's didCompleteWithError (or a late success) lands after the replacement started.
        XCTAssertEqual(ledger.role(of: 1, jobA), .stale)
        XCTAssertTrue(ledger.completed(part, task: 1, cancelled: true, savedResumeData: true).isEmpty)
        XCTAssertTrue(ledger.settle(part, task: 1).isEmpty)
        answer(ledger.settle(part, task: 2), nil)
        XCTAssertEqual(answers, ["first:cancelled", "second:ok"])
        XCTAssertFalse(ledger.isPending(part))
        XCTAssertEqual(ledger.role(of: 1, jobA), .stale, "still stale once nothing is pending")
        XCTAssertEqual(ledger.role(of: 2, jobA), .stale, "the winner's duplicate callbacks too")
    }

    func testDiscoveryOfACancelledFetchCannotClaimTheNextFetch() throws {
        let first = try fetch(jobA, "a", task: nil)
        answer(ledger.settleAll(part), cancelled) // cancel before discovery completed
        let second = try fetch(jobB, "b", task: nil) // same path, another mirror
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(ledger.awaitsTask(part, generation: first))
        XCTAssertFalse(ledger.claim(part, generation: first, task: 5), "A's delayed discovery must not serve B")
        XCTAssertNil(ledger.owner(part))
        XCTAssertTrue(ledger.claim(part, generation: second, task: 6))
        answer(ledger.settle(part, task: 6), nil)
        XCTAssertEqual(answers, ["a:cancelled", "b:ok"])
    }

    func testRestoredTasksMayPublishOnlyTheirOwnDownloadWhileUnclaimed() throws {
        // Cold relaunch, nothing pending: a finished task nobody claimed may publish its file.
        XCTAssertEqual(ledger.role(of: 3, jobA), .unclaimed)
        // A fetch of the same download is discovering: still allowed (its start then finds the file).
        try fetch(jobA, "a", task: nil)
        XCTAssertEqual(ledger.role(of: 3, jobA), .unclaimed)
        XCTAssertEqual(ledger.role(of: 3, jobB), .stale, "a task for another URL must not touch the fetch's path")
        XCTAssertTrue(ledger.completed(part, task: 3, cancelled: false, savedResumeData: false).isEmpty, "it answers nothing")
        XCTAssertTrue(ledger.isPending(part))
        let generation = try XCTUnwrap(ledger.generation(part))
        XCTAssertFalse(ledger.claim(part, generation: generation, task: 3), "a discovery snapshot that still showed it running must not adopt it")
        XCTAssertTrue(ledger.claim(part, generation: generation, task: 4))
        XCTAssertEqual(ledger.role(of: 3, jobA), .stale, "once another task owns the path")
        answer(ledger.settle(part, task: 4), nil)
        // A task passed over by discovery stays stale for good.
        ledger.retire(9)
        XCTAssertEqual(ledger.role(of: 9, jobA), .stale)
        XCTAssertEqual(answers, ["a:ok"])
    }

    func testCancelSettlesOnceWhicheverCallbackComesFirst() throws {
        // didCompleteWithError without resume data waits for the resume-data handler.
        try fetch(jobA, "a", task: 1); ledger.cancelling(task: 1)
        XCTAssertTrue(ledger.completed(part, task: 1, cancelled: true, savedResumeData: false).isEmpty)
        answer(ledger.resumeDataArrived(part, task: 1), cancelled)
        // didCompleteWithError carrying resume data settles; the later handler finds nothing left and may not write.
        try fetch(jobA, "b", task: 2); ledger.cancelling(task: 2)
        answer(ledger.completed(part, task: 2, cancelled: true, savedResumeData: true), cancelled)
        XCTAssertFalse(ledger.isCancelling(task: 2))
        XCTAssertEqual(ledger.role(of: 2, jobA), .stale)
        XCTAssertTrue(ledger.resumeDataArrived(part, task: 2).isEmpty)
        XCTAssertEqual(answers, ["a:cancelled", "b:cancelled"])
    }

    func testFinishAndErrorAnswerEveryWaiterOnce() throws {
        let generation = try fetch(jobA, "a", task: nil)
        XCTAssertNil(ledger.wait(jobA, waiter("b")), "a second fetch joins the running generation")
        XCTAssertTrue(ledger.claim(part, generation: generation, task: 7))
        XCTAssertFalse(ledger.claim(part, generation: generation, task: 8), "a late start must not steal ownership")
        XCTAssertEqual(ledger.owner(part), 7)
        XCTAssertTrue(ledger.settle(part, task: 8).isEmpty)
        answer(ledger.settle(part, task: 7), nil)
        XCTAssertTrue(ledger.settle(part, task: 7).isEmpty)

        try fetch(jobA, "c", task: 9)
        answer(ledger.completed(part, task: 9, cancelled: false, savedResumeData: false), LocalAiError("download_failed", "x"))
        XCTAssertEqual(answers, ["a:ok", "b:ok", "c:download_failed"])
    }

    func testCancelWithoutTaskAnswersAndLateCallbacksAreNoOps() throws {
        let generation = try fetch(jobA, "a", task: nil)
        answer(ledger.settleAll(part), cancelled)
        XCTAssertFalse(ledger.isPending(part))
        XCTAssertFalse(ledger.claim(part, generation: generation, task: 1), "a start that was already queued finds nothing to serve")
        XCTAssertNil(ledger.owner(part))
        XCTAssertTrue(ledger.settle(part, task: 1).isEmpty)
        XCTAssertTrue(ledger.settleAll(part).isEmpty)
        XCTAssertEqual(answers, ["a:cancelled"])
    }
}
