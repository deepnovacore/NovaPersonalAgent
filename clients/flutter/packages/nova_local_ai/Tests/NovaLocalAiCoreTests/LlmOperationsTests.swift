import XCTest
@testable import NovaLocalAiCore

/// The generation and load fencing `LlmEngine` relies on, driven the way its MLX tasks call back on the main queue.
final class LlmOperationsTests: XCTestCase {
    private var log: [String] = []
    private var routes: [String] = [] // "owner>id" of every event
    private var foreground = true
    private lazy var ops = LlmOperations(isForeground: { [unowned self] in foreground }) { [unowned self] owner, id, fields in
        let kind = fields["done"] != nil ? "done" : fields["error"].map { "error=\($0)" } ?? fields["text"].map { "text=\($0)" } ?? "?"
        log.append("\(id):\(kind)")
        routes.append("\(owner)>\(id)")
    }
    private var stops = 0

    private func begin(_ id: String, owner: String = "A") -> Int? {
        var serial: Int?
        let error = ops.beginGeneration(id: id, owner: owner) { value in serial = value; return { [unowned self] in stops += 1 } }
        return error == nil ? serial : nil
    }
    private func retire(_ serial: Int, failure: String? = nil) {
        ops.retire(serial, failure: failure, promptTokens: 3, outputTokens: 5) { log.append("saved") }
    }

    func testCancelAcknowledgesOnlyAfterTheGenerationRetires() throws {
        let serial = try XCTUnwrap(begin("g1"))
        ops.deliver(serial, ["text": "a"])
        ops.cancel(id: "g1") { self.log.append("ack") }
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(log, ["g1:text=a"])
        XCTAssertNil(begin("g2"), "still busy until the task retires")
        ops.cancel(id: nil) { self.log.append("ack2") } // a second cancel stops nothing more and waits too
        XCTAssertEqual(stops, 1)
        retire(serial)
        XCTAssertEqual(log, ["g1:text=a", "g1:error=cancelled", "ack", "ack2"])
        XCTAssertFalse(ops.isGenerating)
    }

    func testCancelThenGenerateSucceeds() throws {
        let first = try XCTUnwrap(begin("g1"))
        ops.cancel(id: "g1") { [unowned self] in XCTAssertNotNil(begin("g2"), "the ack means a new generation can start") }
        retire(first)
        XCTAssertTrue(ops.isGenerating)
        XCTAssertEqual(log, ["g1:error=cancelled"])
    }

    func testCompletionThatRacesACancelReportsCancelledAndKeepsNoSession() throws {
        // The task finished streaming (its own flag never saw the cancel) but has not reached the main queue yet.
        let serial = try XCTUnwrap(begin("g1"))
        ops.cancel(id: nil) {}
        retire(serial)
        XCTAssertEqual(log, ["g1:error=cancelled"], "no done, and onDone did not save the session")
    }

    func testExactlyOneTerminalEventAndStaleCallbacksAreDropped() throws {
        let serial = try XCTUnwrap(begin("g1"))
        retire(serial)
        XCTAssertEqual(log, ["saved", "g1:done"])
        ops.deliver(serial, ["text": "late"])
        retire(serial, failure: "generation_failed")
        ops.cancel(id: "g1") { self.log.append("ack") } // unknown or finished ids are acknowledged at once
        XCTAssertEqual(log, ["saved", "g1:done", "ack"])

        let failing = try XCTUnwrap(begin("g2"))
        retire(failing, failure: "generation_failed")
        XCTAssertEqual(log.last, "g2:error=generation_failed")
    }

    func testCancelForAnotherIdIsIgnored() throws {
        let serial = try XCTUnwrap(begin("g1"))
        ops.cancel(id: "other") { self.log.append("ack") }
        XCTAssertEqual(stops, 0)
        retire(serial)
        XCTAssertEqual(log, ["ack", "saved", "g1:done"])
    }

    func testAbortEndsOnceAndFreesTheEngineImmediately() throws {
        let serial = try XCTUnwrap(begin("g1"))
        ops.cancel(id: "g1") { self.log.append("ack") }
        ops.abort()
        XCTAssertEqual(stops, 1, "already stopped by the cancel")
        XCTAssertEqual(log, ["g1:error=cancelled", "ack"])
        let next = try XCTUnwrap(begin("g2"))
        // The aborted task's chunks and completion arrive late and must not touch g2.
        ops.deliver(serial, ["text": "stale"])
        retire(serial)
        XCTAssertTrue(ops.isGenerating)
        ops.deliver(next, ["text": "b"])
        retire(next)
        XCTAssertEqual(log, ["g1:error=cancelled", "ack", "g2:text=b", "saved", "g2:done"])
        ops.abort() // nothing running: no event
        XCTAssertEqual(log.count, 5)
    }

    // MARK: Loads

    private var answers: [String] = []
    private func waiter(_ name: String) -> LlmOperations.Completion { { [unowned self] in answers.append("\(name):\($0?.code ?? "ok")") } }
    private func request(_ directory: String = "/m/a", _ context: Int = 4096) -> LlmLoadRequest { LlmLoadRequest(directory: directory, contextTokens: context) }
    private func answer(_ finished: (outcome: LlmOperations.LoadOutcome, waiters: [LlmOperations.Completion])?) {
        guard let finished else { return }
        let error: LocalAiError? = switch finished.outcome { case .loaded: nil; case .failed(let e): e; case .background: LlmOperations.background }
        finished.waiters.forEach { $0(error) }
    }

    func testAbandonedLoadCannotCompleteALaterLoad() {
        XCTAssertEqual(ops.requestLoad(request(), waiter("a")), .start)
        let a = ops.beginLoad(request(), waiter("a"))
        ops.release().forEach { $0(LocalAiError("cancelled", "unloaded")) } // unload
        XCTAssertEqual(ops.requestLoad(request(), waiter("b")), .start, "same directory again after the unload")
        let b = ops.beginLoad(request(), waiter("b"))
        XCTAssertEqual(ops.requestLoad(request(), waiter("b2")), .answered, "joins")
        XCTAssertNil(ops.finishLoad(a, failure: nil), "A's completion is stale")
        XCTAssertTrue(ops.isLoading)
        answer(ops.finishLoad(b, failure: nil))
        XCTAssertNil(ops.finishLoad(b, failure: nil))
        XCTAssertFalse(ops.isLoading)
        XCTAssertEqual(ops.loaded, request())
        XCTAssertEqual(answers, ["a:cancelled", "b:ok", "b2:ok"])
        XCTAssertEqual(ops.requestLoad(request("/m/other"), waiter("c")), .start, "another directory loads anew")
    }

    func testJoinedLoadSucceedsOnlyWithItsOwnContext() {
        XCTAssertEqual(ops.requestLoad(request(), waiter("a")), .start)
        let token = ops.beginLoad(request(), waiter("a"))
        XCTAssertEqual(ops.requestLoad(request(), waiter("a2")), .answered)
        XCTAssertEqual(ops.requestLoad(request("/m/a", 8192), waiter("b")), .answered, "same weights: no second load")
        XCTAssertEqual(answers, ["a:cancelled", "a2:cancelled"], "superseded at once; their 4096 will not be in effect")
        let finished = ops.finishLoad(token, failure: nil)
        XCTAssertEqual(finished?.outcome, .loaded(request("/m/a", 8192)))
        answer(finished)
        XCTAssertEqual(answers.last, "b:ok")
        XCTAssertEqual(ops.loaded?.contextTokens, 8192)
    }

    func testLoadedModelTakesTheMostRecentContext() {
        _ = ops.requestLoad(request(), waiter("a"))
        answer(ops.finishLoad(ops.beginLoad(request(), waiter("a")), failure: nil))
        XCTAssertEqual(ops.requestLoad(request("/m/a", 2048), waiter("b")), .answered)
        XCTAssertEqual(ops.loaded, request("/m/a", 2048), "what generate builds its session with")
        let failed = ops.beginLoad(request("/m/z"), waiter("z"))
        answer(ops.finishLoad(failed, failure: LocalAiError("load_failed", "x")))
        XCTAssertNil(ops.loaded)
        XCTAssertEqual(answers, ["a:ok", "b:ok", "z:load_failed"])
    }

    func testBackgroundRefusesLoadAndGenerate() throws {
        foreground = false
        XCTAssertEqual(ops.requestLoad(request(), waiter("a")), .answered)
        XCTAssertEqual(answers, ["a:background"])
        XCTAssertEqual(ops.admission()?.code, "background")
        var started = false
        XCTAssertEqual(ops.beginGeneration(id: "g1", owner: "A") { _ in started = true; return {} }?.code, "background")
        XCTAssertFalse(started)
        XCTAssertFalse(ops.isGenerating)
        XCTAssertEqual(log, [], "a refused generate gets no events: the method call itself fails")
        foreground = true
        XCTAssertNotNil(begin("g2"))
        XCTAssertEqual(ops.beginGeneration(id: "g3", owner: "A") { _ in {} }?.code, "busy")
    }

    func testLoadThatFinishesInTheBackgroundIsNotKept() {
        XCTAssertEqual(ops.requestLoad(request(), waiter("a")), .start)
        let token = ops.beginLoad(request(), waiter("a"))
        foreground = false // the app left before didEnterBackground reached the engine
        let finished = ops.finishLoad(token, failure: nil)
        XCTAssertEqual(finished?.outcome, .background)
        answer(finished)
        XCTAssertNil(ops.loaded)
        XCTAssertEqual(answers, ["a:background"])
    }

    func testEventsGoToTheInstanceThatStartedTheGeneration() throws {
        let first = try XCTUnwrap(begin("g1", owner: "app"))
        ops.deliver(first, ["text": "a"])
        retire(first)
        let second = try XCTUnwrap(begin("g2", owner: "schedule"))
        ops.cancel(id: nil) {} // from any instance
        retire(second)
        XCTAssertEqual(routes, ["app>g1", "app>g1", "schedule>g2"])
    }

    func testReleaseEndsTheGenerationAndAbandonsTheLoad() throws {
        _ = ops.requestLoad(request(), waiter("a"))
        answer(ops.finishLoad(ops.beginLoad(request(), waiter("a")), failure: nil))
        let serial = try XCTUnwrap(begin("g1"))
        let token = ops.beginLoad(request("/m/b"), waiter("b"))
        ops.release().forEach { $0(LocalAiError("cancelled", "unloaded")) }
        XCTAssertEqual(log, ["g1:error=cancelled"])
        XCTAssertNil(ops.finishLoad(token, failure: nil))
        retire(serial)
        XCTAssertNil(ops.loaded)
        XCTAssertFalse(ops.isLoading)
        XCTAssertEqual(answers, ["a:ok", "b:cancelled"])
        XCTAssertEqual(log, ["g1:error=cancelled"], "exactly one terminal event")
    }
}
