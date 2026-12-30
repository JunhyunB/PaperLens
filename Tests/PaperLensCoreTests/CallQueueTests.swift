import XCTest
@testable import PaperLensCore

final class CallQueueTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pl-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// A stand-in tool: a shell script.
    private func tool(_ script: String, name: String = "tool") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try ("#!/bin/bash\n" + script).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    // MARK: - Many calls at once

    /// The Claude CLI gives up when no text arrives within 3 seconds. With 26 papers at three calls each the
    /// text used to arrive too late: every call held two of the 64 threads the system hands out.
    func testManyCallsAtOnceAllGetTheirText() async throws {
        let exe = try tool("if ! read -r -t 3 line; then echo 'no stdin data received in 3s' >&2; exit 1; fi; sleep 6; echo \"$line\"")
        let failures = await withTaskGroup(of: String?.self) { group in
            for i in 0..<78 {
                group.addTask {
                    guard let r = try? await CLIRunner.run(executable: exe, arguments: [], stdin: "text \(i)\n", timeout: 60) else { return "\(i): not started" }
                    return r.exitCode == 0 && r.stdout == "text \(i)\n" ? nil : "\(i): \(r.stderr)"
                }
            }
            var out: [String] = []
            for await f in group { if let f { out.append(f) } }
            return out
        }
        XCTAssertEqual(failures.count, 0, "\(failures.count) of 78 calls failed: \(failures.prefix(2))")
    }

    // MARK: - Reading a failure (the real tools' words, 2026-12-25)

    private func at(_ s: String) -> Date { try! Date(s, strategy: .iso8601) }

    func testWhenALimitEnds() {
        let now = at("2026-12-25T06:40:00+09:00")
        func reset(_ s: String, _ from: Date? = nil) -> Date? { CallTrouble.resetTime(in: s, now: from ?? now) }
        XCTAssertEqual(reset("You've hit your 5-hour limit · resets 8:40am (Asia/Seoul)"), at("2026-12-25T08:40:00+09:00"))
        XCTAssertEqual(reset("You've hit your 5-hour limit · resets 1am (Asia/Seoul)"), at("2026-12-26T01:00:00+09:00"))
        XCTAssertEqual(reset("You've hit your weekly limit · resets Dec 28 at 6pm (Asia/Seoul)"), at("2026-12-28T18:00:00+09:00"))
        XCTAssertEqual(reset("You've hit your weekly limit · resets Jan 2 at 9:30am (Asia/Seoul)"), at("2027-01-02T09:30:00+09:00"))
        XCTAssertEqual(reset("resets 12am (America/New_York)"), at("2026-12-25T00:00:00-05:00"))
        let here = Calendar.current
        XCTAssertEqual(reset("purchase more credits or try again at Dec 28th, 2026 6:05 PM."),
                       here.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 18, minute: 5)))
        XCTAssertEqual(reset("or try again at 8:45 AM.").map { here.dateComponents([.hour, .minute], from: $0) }, DateComponents(hour: 8, minute: 45))
        XCTAssertNil(reset("You've hit your monthly spend limit"))
        // Read a moment after the reset: go on now, not tomorrow.
        let late = at("2026-12-25T08:41:00+09:00")
        XCTAssertEqual(reset("You've hit your 5-hour limit · resets 8:40am (Asia/Seoul)", late), late)
    }

    func testWhatAFailureMeans() {
        func code(_ s: String, _ status: Int? = nil, _ kind: String? = nil) -> String { CallTrouble.error(s, status: status, kind: kind).code }
        XCTAssertEqual(code("You've hit your 5-hour limit · resets 8:40am (Asia/Seoul)", 429, "usage_limit_reached"), "USAGE_LIMIT")
        XCTAssertEqual(code("You've hit your Opus limit · resets Dec 28 at 6pm (Asia/Seoul)"), "USAGE_LIMIT")
        XCTAssertEqual(code("API Error: Server is temporarily limiting requests (not your usage limit) · Number of concurrent connections has exceeded your rate limit", 429), "BUSY")
        XCTAssertEqual(code("API Error: 529 Overloaded. This is a server-side issue, usually temporary — try again in a moment.", 529), "BUSY")
        XCTAssertEqual(code("API Error: Connection refused — a firewall or proxy may be blocking it (ECONNREFUSED)", nil, "connection_failed"), "BUSY")
        XCTAssertEqual(code("API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)"), "BUSY")
        XCTAssertEqual(code("Error: Input must be provided either through stdin or as a prompt argument when using --print"), "BUSY")
        XCTAssertEqual(code("Not logged in · Please run /login"), "AUTH_EXPIRED")
        XCTAssertEqual(code("API Error: Fable 5.1's safeguards flagged this message", 400), "CLI_ERROR")
        XCTAssertEqual(code("You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro) or try again at 8:45 AM."), "USAGE_LIMIT")
        XCTAssertEqual(code("Selected model is at capacity. Please try a different model."), "BUSY")
        XCTAssertEqual(code("We’re currently experiencing high demand, which may cause temporary errors."), "BUSY")
        XCTAssertEqual(code("exceeded retry limit, last status: 429 Too Many Requests. Try again later."), "BUSY")
        XCTAssertEqual(CallTrouble.limitName("You've hit your 5-hour limit · resets"), "5-hour limit")
        XCTAssertEqual(CallTrouble.limitName("You've hit your weekly limit · resets"), "weekly limit")
        XCTAssertEqual(CallTrouble.limitName("You've hit your Opus limit · resets"), "Opus limit")
        XCTAssertEqual(CallTrouble.limitName("You’ve hit your usage limit. Upgrade"), "usage limit")
    }

    /// Codex prints the paper before its error: words in the paper must not count.
    func testCodexIsReadByItsErrorLine() async throws {
        let paper = "We study usage limit prompts. Not logged in, 401 Unauthorized, 429 Too Many Requests."
        func failure(_ last: String) async throws -> TranslationError? {
            let exe = try tool("cat > /dev/null; printf 'user\\n\(paper)\\n\\n\(last)\\n' >&2; exit 1", name: "codex-\(UUID().uuidString)")
            do { _ = try await CodexCLIProvider(executableOverride: exe.path).completeJSON(instructions: "i", input: "x", schema: "{}"); return nil } catch { return error as? TranslationError }
        }
        let limit = try await failure("ERROR: You’ve hit your usage limit. Visit x or try again at Dec 28th, 2026 6:05 PM.")
        XCTAssertEqual(limit?.code, "USAGE_LIMIT")
        let other = try await failure("ERROR: The model gpt-0 does not exist")
        XCTAssertEqual(other?.code, "CLI_ERROR")
        XCTAssertEqual(other?.localizedDescription, "CLI failed (exit 1): The model gpt-0 does not exist")
        let out = try await failure("ERROR: Not logged in")
        XCTAssertEqual(out?.code, "AUTH_EXPIRED")
    }

    // MARK: - The line

    /// Counts what runs at the same time and answers by a plan.
    private actor Script {
        var running = 0, most = 0, calls: [String] = []
        var plan: [TranslationError?]
        init(_ plan: [TranslationError?] = []) { self.plan = plan }
        func begin(_ who: String) -> TranslationError? {
            running += 1; most = max(most, running); calls.append(who)
            return plan.isEmpty ? nil : plan.removeFirst()
        }
        func end() { running -= 1 }
        func call(_ who: String, seconds: Double = 0.02) async throws -> String {
            let answer = begin(who)
            try? await Task.sleep(for: .seconds(seconds))
            end()
            if let answer { throw answer }
            return who
        }
    }

    private func quick(busy: [TimeInterval] = [0.1, 0.1, 0.1]) -> CallQueue.Waits {
        var w = CallQueue.Waits()
        w.busy = busy; w.margin = 0.2; w.unknownLimit = 0.3
        return w
    }

    func testPapersStartedFirstGoFirst() async throws {
        let queue = CallQueue(limit: 2), script = Script()
        let first = 1, second = 2
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Two calls of the second paper are already running when both papers line up.
            for _ in 0..<2 { group.addTask { _ = try await queue.run(place: second) { try await script.call("b", seconds: 0.3) } } }
            try await Task.sleep(for: .milliseconds(100))
            for _ in 0..<3 { group.addTask { _ = try await queue.run(place: second) { try await script.call("b") } } }
            try await Task.sleep(for: .milliseconds(50))
            for _ in 0..<3 { group.addTask { _ = try await queue.run(place: first) { try await script.call("a") } } }
            group.addTask { _ = try await queue.run(place: 0) { try await script.call("now") } }
            try await group.waitForAll()
        }
        let calls = await script.calls, most = await script.most
        // Two places come free at the same moment, so the two calls that take them may note themselves in either order.
        XCTAssertEqual(calls.count, 9)
        XCTAssertEqual(calls.prefix(2), ["b", "b"])
        XCTAssertEqual(calls.dropFirst(2).prefix(2).sorted(), ["a", "now"])
        XCTAssertEqual(calls.dropFirst(4), ["a", "a", "b", "b", "b"])
        XCTAssertEqual(most, 2)
    }

    func testAUsedUpLimitIsWaitedForAndNothingIsLost() async throws {
        let until = Date().addingTimeInterval(0.4)
        let limit = TranslationError.limitReached(until: until, detail: "You've hit your 5-hour limit")
        let queue = CallQueue(limit: 3, waits: quick()), script = Script([limit, limit, limit])
        let place = 1
        let seen = Task { () -> [CallQueue.Pause?] in
            var all: [CallQueue.Pause?] = []
            for await p in queue.pauses { all.append(p); if p == nil { break } }
            return all
        }
        let answers = try await withThrowingTaskGroup(of: String.self) { group in
            for i in 0..<6 { group.addTask { try await queue.run(place: place) { try await script.call("\(i)") } } }
            var out: Set<String> = []
            for try await a in group { out.insert(a) }
            return out
        }
        XCTAssertEqual(answers.count, 6)
        XCTAssertGreaterThan(Date(), until, "went on before the limit was over")
        let calls = await script.calls
        XCTAssertEqual(calls.count, 9, "only the three refused calls were made twice")
        let pauses = await seen.value
        XCTAssertEqual(pauses.count, 2)
        XCTAssertEqual(pauses.first??.kind, .limit)
        XCTAssertEqual(pauses.first??.untilIsKnown, true)
    }

    func testAfterAWaitOneCallGoesAhead() async throws {
        let busy = TranslationError.busy("Overloaded")
        // Three at once are refused, the first one after the wait too, the next one works.
        let queue = CallQueue(limit: 3, waits: quick()), script = Script([busy, busy, busy, busy])
        let place = 1
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<6 { group.addTask { _ = try await queue.run(place: place) { try await script.call("\(i)", seconds: 0.05) } } }
            try await group.waitForAll()
        }
        let calls = await script.calls
        XCTAssertEqual(calls.count, 10, "one refused call in the second round, not three")
    }

    func testTryNowEndsTheWait() async throws {
        let queue = CallQueue(limit: 1), script = Script([.limitReached(until: Date().addingTimeInterval(3600), detail: "x")])
        let task = Task { try await queue.run(place: 1) { try await script.call("a") } }
        try await Task.sleep(for: .milliseconds(200))
        await queue.tryNow()
        let answer = try await task.value
        XCTAssertEqual(answer, "a")
    }

    func testCancellingWhileWaiting() async throws {
        let queue = CallQueue(limit: 1), script = Script([.limitReached(until: nil, detail: "x")])
        let task = Task { try await queue.run(place: 1) { try await script.call("a") } }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do { _ = try await task.value; XCTFail("should throw") } catch { XCTAssertTrue(error is CancellationError) }
        // The line still works for others.
        await queue.tryNow()
        let answer = try await queue.run(place: 2) { try await script.call("b") }
        XCTAssertEqual(answer, "b")
    }

    // MARK: - Whole runs

    private func paper(_ n: Int, id: String = "x") -> PaperDocument {
        func p(_ i: Int) -> Paragraph { Paragraph(id: "p\(i)", sentences: [Sentence(id: "p\(i)-s1", text: "This is paragraph number \(i).")]) }
        return PaperDocument(paper: Paper(id: id, source: .arxivHTML, arxivId: nil, title: p(0), authors: [], abstract: nil,
                                          sections: [Section(id: "S1", level: 1, blocks: (1...n).map { .paragraph(p($0)) })], inlineMath: [:],
                                          meta: PaperMeta(extractorVersion: "t")))
    }

    /// Translates everything, except where `trouble` says otherwise.
    private struct Fake: TranslationProvider {
        let id = "t", displayName = "t"
        let model: String? = "m"
        let trouble: @Sendable ([String]) async -> TranslationError?
        func healthCheck() async -> ProviderHealth { ProviderHealth(installed: true) }
        func completeJSON(instructions: String, input: String, schema: String) async throws -> Any { [:] as [String: Any] }
        func translate(_ request: TranslationRequest) async throws -> [ParagraphOutput] {
            if let e = await trouble(request.paragraphs.map(\.id)) { throw e }
            return request.paragraphs.map { p in ParagraphOutput(id: p.id, sentences: p.sentences.map { TranslatedSentence(src: [$0.id], ko: "번역") }) }
        }
    }

    private func options(batch: Int = 2, concurrency: Int = 1) -> TranslationOptions {
        var o = TranslationOptions()
        o.maxParagraphsPerBatch = batch; o.concurrency = concurrency
        return o
    }

    func testTheReasonIsKeptWithTheParagraph() async throws {
        let provider = Fake { $0.contains("p3") ? .cliFailed(code: 1, detail: "API Error: safeguards flagged this message") : nil }
        let out = try await TranslationRunner(document: paper(9), directory: folder, provider: provider).run(options: options()) { _ in }
        XCTAssertEqual(out.progress.failed, 2)
        let saved = try PaperDocument.load(from: folder).translation.paragraphs["p3"]
        XCTAssertEqual(saved?.error, "CLI_ERROR")
        XCTAssertEqual(saved?.errorDetail, "CLI failed (exit 1): API Error: safeguards flagged this message")
        XCTAssertNil(try PaperDocument.load(from: folder).translation.paragraphs["p5"]?.errorDetail)
    }

    func testOneFailureIsTriedAgain() async throws {
        let script = Script([.timeout(300)])
        let provider = Fake { ids in let e = await script.begin(ids[0]); await script.end(); return e }
        let out = try await TranslationRunner(document: paper(9), directory: folder, provider: provider).run(options: options()) { _ in }
        XCTAssertEqual(out.progress.done, out.progress.total)
    }

    /// The same failure over and over: stop and leave the rest untranslated instead of failing all of it.
    func testARunStopsWhenEverythingFails() async throws {
        let provider = Fake { _ in .cliFailed(code: 1, detail: "unknown model") }
        do {
            _ = try await TranslationRunner(document: paper(99), directory: folder, provider: provider).run(options: options()) { _ in }
            XCTFail("should throw")
        } catch { XCTAssertEqual((error as? TranslationError)?.code, "CLI_ERROR") }
        let saved = try PaperDocument.load(from: folder)
        XCTAssertEqual(saved.progress.failed, 10)
        XCTAssertEqual(saved.progress.pending, 90)
        // The next run starts with the untouched ones.
        let first = Script()
        let fine = Fake { ids in _ = await first.begin(ids[0]); return nil }
        let out = try await TranslationRunner(document: saved, directory: folder, provider: fine).run(options: options()) { _ in }
        XCTAssertEqual(out.progress.done, 100)
        let started = await first.calls.first
        XCTAssertEqual(started, "p10")
    }

    func testServersThatStayBusyStopEveryPaperAndFailNone() async throws {
        let queue = CallQueue(limit: 3, waits: quick(busy: [0.05, 0.05]))
        let provider = Fake { _ in .busy("529 Overloaded") }
        let codes = await withTaskGroup(of: String?.self) { group in
            for i in 0..<4 {
                let dir = folder.appendingPathComponent("\(i)"), doc = paper(20, id: "\(i)")
                group.addTask {
                    do { _ = try await TranslationRunner(document: doc, directory: dir, provider: provider, queue: queue).run { _ in }; return nil }
                    catch { return (error as? TranslationError)?.code }
                }
            }
            return await group.reduce(into: [String?]()) { $0.append($1) }
        }
        XCTAssertEqual(codes, ["BUSY", "BUSY", "BUSY", "BUSY"])
        for i in 0..<4 { XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(i)/translation.json").path)) }
    }

    /// The night of 2026-12-25 again: 26 papers at three calls each, and a limit that runs out in the middle.
    /// The stand-in behaves like the Claude CLI: it gives up when no text arrives within 3 seconds.
    func testTwentySixPapersAtOnce() async throws {
        let over = Date().addingTimeInterval(12)
        let exe = try tool("""
        exec /usr/bin/python3 -I -c '
        import sys,json,select,time,os
        if not select.select([sys.stdin],[],[],3)[0]:
            print("Error: Input must be provided either through stdin or as a prompt argument when using --print",file=sys.stderr); sys.exit(1)
        d=json.loads(sys.stdin.read().split("INPUT",1)[1])
        now=time.time()
        if \(Date().timeIntervalSince1970 + 5) < now < \(over.timeIntervalSince1970):
            print(json.dumps({"type":"result","is_error":True,"api_error_status":429,"api_error":"usage_limit_reached","result":"You\\u0027ve hit your 5-hour limit"})); sys.exit(1)
        time.sleep(0.5)
        print(json.dumps({"type":"result","is_error":False,"structured_output":{"paragraphs":[{"id":p["id"],"sentences":[{"src":[s["id"]],"ko":"번역"} for s in p["sentences"]]} for p in d["paragraphs"]]}}))
        '
        """, name: "claude")
        var waits = quick(); waits.unknownLimit = 2
        let queue = CallQueue(limit: 9, waits: waits)
        let results = await withTaskGroup(of: PaperDocument.Progress?.self) { group in
            for i in 0..<26 {
                let dir = folder.appendingPathComponent("\(i)"), doc = paper(59, id: "\(i)")
                group.addTask {
                    var o = TranslationOptions(); o.concurrency = 3
                    return try? await TranslationRunner(document: doc, directory: dir, provider: ClaudeCLIProvider(executableOverride: exe.path), queue: queue).run(options: o) { _ in }.progress
                }
            }
            return await group.reduce(into: [PaperDocument.Progress?]()) { $0.append($1) }
        }
        XCTAssertGreaterThan(Date(), over)
        XCTAssertEqual(results.compactMap { $0?.done }.reduce(0, +), 26 * 60)
        XCTAssertEqual(results.compactMap { $0?.failed }.reduce(0, +), 0)
    }

    // MARK: - The record

    func testFailureLogKeepsTheNewerHalf() throws {
        let log = FailureLog(directory: folder, maxBytes: 2000)
        for i in 0..<100 { log.add("호출 실패", "논문", "이유 \(i)\n둘째 줄") }
        let lines = try String(contentsOf: log.url, encoding: .utf8).split(separator: "\n")
        XCTAssertTrue(lines.last!.hasSuffix("이유 99 둘째 줄"), String(lines.last!))
        XCTAssertLessThan(lines.count, 60)
        XCTAssertNotNil(lines[0].firstMatch(of: #/^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d  \|  호출 실패/#), String(lines[0]))
    }
}
