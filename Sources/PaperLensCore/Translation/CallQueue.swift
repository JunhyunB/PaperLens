import Foundation

/// The one line all translation calls of the app stand in, however many papers are being translated.
///
/// - Only so many calls run at a time. Papers started first go first, so with 26 papers a few finish early
///   instead of all of them crawling along.
/// - When a call comes back because the usage limit is reached or the servers are busy, nobody starts a new
///   call until the wait is over. The refused call goes back in line, so its paragraphs are not lost. After
///   the wait a single call goes ahead, and the others follow once it succeeds.
public actor CallQueue {
    public struct Pause: Equatable, Sendable {
        public enum Kind: Sendable { case limit, busy }
        public var kind: Kind
        /// When calls go on.
        public var until: Date
        /// False when the tool did not say when the limit ends: `until` is only the next look.
        public var untilIsKnown: Bool
        /// The tool's own words.
        public var detail: String
    }

    public struct Waits: Sendable {
        /// After a busy answer, one after the other; a success starts over. When they are used up, the runs stop.
        /// (The Claude CLI has already tried for about three minutes by itself before it says busy.)
        public var busy: [TimeInterval] = [30, 60, 120, 300, 600, 600, 600]
        /// Added to the time the tool names for the end of a limit, which it rounds to minutes.
        public var margin: TimeInterval = 60
        /// Between two looks when the tool does not name a time.
        public var unknownLimit: TimeInterval = 900
        public init() {}
    }

    /// The current wait, on every change. For one reader.
    public nonisolated let pauses: AsyncStream<Pause?>

    private struct Waiter {
        let id: UUID
        let place: Int
        let number: Int
        let go: CheckedContinuation<Void, Error>
    }

    private let limit: Int
    private let waits: Waits
    private let report: AsyncStream<Pause?>.Continuation
    private var pause: Pause?
    private var waiting: [Waiter] = []
    private var running = 0
    private var numbers = 0
    /// Goes up with every pause. A call that started before a pause says nothing about the time after it.
    private var round = 0
    /// Between a pause and the next success: one call at a time.
    private var probing = false
    private var busyCount = 0
    private var timer: Task<Void, Never>?

    public init(limit: Int, waits: Waits = Waits()) {
        self.limit = max(1, limit)
        self.waits = waits
        (pauses, report) = AsyncStream.makeStream(of: Pause?.self, bufferingPolicy: .bufferingNewest(1))
    }

    deinit { timer?.cancel(); report.finish() }

    /// Makes one call when it is its turn, again and again while the answer is "limit reached" or "busy".
    /// A lower `place` goes first: the app numbers the runs in the order they were started.
    public func run<T: Sendable>(place: Int, _ call: @Sendable () async throws -> T) async throws -> T {
        while true {
            try await enter(place)
            let started = round
            do {
                let value = try await call()
                if started == round { busyCount = 0; probing = false }
                leave()
                return value
            } catch TranslationError.limitReached(let until, let detail) {
                if started == round || pause?.kind == .busy {
                    let end = until.map { max($0, Date()).addingTimeInterval(waits.margin) }
                    hold(Pause(kind: .limit, until: end ?? Date().addingTimeInterval(waits.unknownLimit), untilIsKnown: end != nil, detail: detail))
                }
                leave()
            } catch TranslationError.busy(let detail) {
                if started == round {
                    busyCount += 1
                    guard busyCount <= waits.busy.count else {
                        giveUp(.busy(detail))
                        leave()
                        throw TranslationError.busy(detail)
                    }
                    hold(Pause(kind: .busy, until: Date().addingTimeInterval(waits.busy[busyCount - 1]), untilIsKnown: true, detail: detail))
                }
                leave()
            } catch {
                leave()
                throw error
            }
        }
    }

    /// Ends the current wait: the person asked, or chose another engine or model.
    public func tryNow() {
        guard pause != nil else { return }
        timer?.cancel()
        endPause()
    }

    // MARK: - The line

    private var allowed: Int { pause != nil ? 0 : probing ? 1 : limit }

    private func enter(_ place: Int) async throws {
        let id = UUID()
        numbers += 1
        let number = numbers
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (go: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { go.resume(throwing: CancellationError()); return }
                waiting.append(Waiter(id: id, place: place, number: number, go: go))
                admit()
            }
        } onCancel: {
            Task { await self.drop(id) }
        }
    }

    private func leave() {
        running -= 1
        admit()
    }

    private func admit() {
        while running < allowed, let next = waiting.indices.min(by: { (waiting[$0].place, waiting[$0].number) < (waiting[$1].place, waiting[$1].number) }) {
            running += 1
            waiting.remove(at: next).go.resume()
        }
    }

    private func drop(_ id: UUID) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).go.resume(throwing: CancellationError())
    }

    // MARK: - Waiting

    private func hold(_ p: Pause) {
        round += 1
        probing = true
        pause = p
        report.yield(p)
        timer?.cancel()
        let mine = round
        timer = Task { [weak self] in
            // By the clock and in short steps: the Mac may sleep for hours in between.
            while case let left = p.until.timeIntervalSinceNow, left > 0 {
                do { try await Task.sleep(for: .seconds(min(left, 20))) } catch { return }
            }
            await self?.waited(mine)
        }
    }

    private func waited(_ which: Int) {
        if which == round, pause != nil { endPause() }
    }

    private func endPause() {
        pause = nil
        report.yield(nil)
        admit()
    }

    /// Waiting did not help: everyone in line stops with the same reason, and the next run starts fresh.
    private func giveUp(_ error: TranslationError) {
        busyCount = 0
        probing = false
        let all = waiting
        waiting = []
        for w in all { w.go.resume(throwing: error) }
    }
}
