import Foundation

public struct TranslationOptions: Sendable {
    public var promptVersion = TranslationPrompt.version
    public var concurrency = 2
    public var maxParagraphsPerBatch = 10
    public var maxCharactersPerBatch = 6000
    /// Web pages have many short units (labels, cells): pack more of them into one call.
    public static let webParagraphsPerBatch = 30
    public var retryFailed = true
    /// Translate at most this many pending paragraphs (testing).
    public var limit: Int? = nil
    /// Restrict to these paragraph ids (retry a single paragraph).
    public var onlyParagraphIDs: Set<String>? = nil
    /// Re-translate everything, discarding existing translations as batches complete.
    public var force = false
    /// Among papers translated at the same time, the lower number goes first.
    public var place = 1

    public init() {}
}

public enum TranslationEvent: Sendable {
    case started(total: Int, batches: Int)
    case batchStarted(ids: [String])
    case paragraphUpdated(TranslatedParagraph)
    case batchFinished(ids: [String], seconds: Double)
    /// One call failed. Its paragraphs get one more try before they are marked as failed.
    case batchFailed(ids: [String], error: String)
    case finished(PaperDocument.Progress)
    case log(String)
}

/// Translates the pending paragraphs of a document, saving after every batch so work can resume.
public actor TranslationRunner {
    /// Called at the start of every batch, so settings changed mid-run apply to the next batch.
    private let providerFactory: @Sendable () -> any TranslationProvider
    private let queue: CallQueue
    private let directory: URL
    private var document: PaperDocument

    public init(document: PaperDocument, directory: URL, provider: any TranslationProvider, queue: CallQueue = CallQueue(limit: 64)) {
        self.init(document: document, directory: directory, queue: queue, providerFactory: { provider })
    }

    /// Papers translated at the same time share one `queue`.
    public init(document: PaperDocument, directory: URL, queue: CallQueue = CallQueue(limit: 64),
                providerFactory: @escaping @Sendable () -> any TranslationProvider) {
        self.document = document
        self.directory = directory
        self.queue = queue
        self.providerFactory = providerFactory
    }

    public var current: PaperDocument { document }

    public func run(options: TranslationOptions = TranslationOptions(),
                    onEvent: @escaping @Sendable (TranslationEvent) -> Void) async throws -> PaperDocument {
        var pending = document.pendingParagraphs(promptVersion: options.promptVersion, retryFailed: options.retryFailed, force: options.force)
        if let only = options.onlyParagraphIDs { pending = pending.filter { only.contains($0.id) } }
        // What failed before goes last, so it cannot keep the rest of the paper waiting again and again.
        let failedBefore = Set(document.translation.paragraphs.values.filter { $0.status == .failed }.map(\.paragraphId))
        pending = pending.filter { !failedBefore.contains($0.id) } + pending.filter { failedBefore.contains($0.id) }
        if let limit = options.limit { pending = Array(pending.prefix(limit)) }
        let batches = Batcher.batches(pending, maxParagraphs: options.maxParagraphsPerBatch, maxCharacters: options.maxCharactersPerBatch)
        onEvent(.started(total: pending.count, batches: batches.count))
        guard !batches.isEmpty else {
            onEvent(.finished(document.progress))
            return document
        }

        let title = document.paper.title.text
        let line = Line(queue: queue, place: options.place, provider: providerFactory)
        let promptVersion = options.promptVersion

        try await withThrowingTaskGroup(of: TranslationError?.self) { group in
            var iterator = batches.makeIterator()
            var running = 0
            var failedInARow = 0
            func launch(_ batch: [Paragraph]) {
                group.addTask {
                    try Task.checkCancellation()
                    let started = Date()
                    let (results, error) = try await Self.translateBatch(batch, title: title, line: line, promptVersion: promptVersion, onEvent: onEvent)
                    try Task.checkCancellation()
                    await self.apply(results)
                    for r in results { onEvent(.paragraphUpdated(r)) }
                    onEvent(.batchFinished(ids: batch.map(\.id), seconds: Date().timeIntervalSince(started)))
                    return error
                }
            }
            while running < max(1, options.concurrency), let next = iterator.next() { launch(next); running += 1 }
            while let error = try await group.next() {
                failedInARow = error == nil ? 0 : failedInARow + 1
                // One batch after the other: the next ones would fail too. The rest stays untranslated, not failed.
                if let error, failedInARow >= Self.failuresToStop { throw error }
                if let next = iterator.next() { launch(next) }
            }
        }
        onEvent(.finished(document.progress))
        return document
    }

    static let failuresToStop = 5

    /// How the batches of one run make their calls.
    struct Line: Sendable {
        let queue: CallQueue
        let place: Int
        let provider: @Sendable () -> any TranslationProvider
    }

    private func apply(_ results: [TranslatedParagraph]) {
        for r in results { document.translation.paragraphs[r.paragraphId] = r }
        do { try document.save(to: directory) } catch { /* keep going; next save retries */ }
    }

    /// True when the "translation" is the source text itself and that text has ordinary English words.
    static func leftUntranslated(_ sentences: [TranslatedSentence], paragraph: Paragraph) -> Bool {
        func squash(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
        let source = squash(paragraph.text)
        guard squash(sentences.map(\.ko).joined(separator: " ")) == source else { return false }
        let plain = source.replacingOccurrences(of: "⟦m\\d+⟧", with: " ", options: .regularExpression)
        let words = plain.split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 3 && $0.allSatisfy(\.isASCII) }
        return words.contains { $0.first?.isLowercase == true } || words.count >= 3
    }

    // MARK: - Batch logic (nonisolated so batches run in parallel)

    /// Failures that every other call would meet as well: stop here, so the rest stays untranslated instead
    /// of failed and the run can go on later. (A used-up limit does not get here: `CallQueue` waits for it.)
    nonisolated static func endsTheRun(_ error: Error) -> Bool {
        switch error as? TranslationError {
        case .authExpired, .busy, .limitReached, .cliNotFound, .cancelled: return true
        case .timeout, .cliFailed, .invalidOutput: return false
        case nil: return error is CancellationError
        }
    }

    /// The error is that of the last call, when the batch got nothing translated.
    nonisolated static func translateBatch(_ batch: [Paragraph], title: String, line: Line, promptVersion: String,
                                           onEvent: @escaping @Sendable (TranslationEvent) -> Void) async throws -> ([TranslatedParagraph], TranslationError?) {
        // The one that made the latest call: the person may change engine or model while the batch waits in line.
        var provider = line.provider()
        var callError: TranslationError?

        func failed(_ p: Paragraph) -> TranslatedParagraph {
            TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .failed, alignment: .paragraph,
                                sentences: [], provider: provider.id, model: provider.model, promptVersion: promptVersion,
                                error: callError?.code ?? "MISSING_OUTPUT",
                                errorDetail: callError?.localizedDescription ?? "답에 이 문단의 번역이 들어 있지 않았습니다.")
        }
        func done(_ p: Paragraph, _ sentences: [TranslatedSentence], _ alignment: AlignmentLevel) -> TranslatedParagraph {
            TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .done, alignment: alignment,
                                sentences: sentences, provider: provider.id, model: provider.model, promptVersion: promptVersion)
        }

        var results: [String: TranslatedParagraph] = [:]
        var fallback: [String: [TranslatedSentence]] = [:]

        func attempt(_ paragraphs: [Paragraph]) async throws -> [Paragraph] {
            // Returns the paragraphs that still need another try.
            let outputs: [ParagraphOutput]
            let ids = paragraphs.map(\.id)
            callError = nil
            do {
                (provider, outputs) = try await line.queue.run(place: line.place) {
                    let provider = line.provider()
                    onEvent(.batchStarted(ids: ids))
                    return (provider, try await provider.translate(TranslationRequest(paperTitle: title, paragraphs: paragraphs)))
                }
            } catch {
                if endsTheRun(error) { throw error }
                let known = error as? TranslationError ?? .cliFailed(code: -1, detail: error.localizedDescription)
                onEvent(.batchFailed(ids: ids, error: known.localizedDescription))
                callError = known
                return paragraphs
            }
            var retry: [Paragraph] = []
            for p in paragraphs {
                guard let out = outputs.first(where: { $0.id == p.id }) else {
                    onEvent(.log("\(p.id): 출력 누락"))
                    retry.append(p)
                    continue
                }
                let sentences = AlignmentValidator.normalized(out.sentences, paragraph: p)
                switch AlignmentValidator.validate(sentences, paragraph: p) {
                case .valid:
                    results[p.id] = done(p, sentences, .sentence)
                    // The model sometimes hands a short heading or label back in English. Ask once more;
                    // if it comes back the same again (a name, an identifier) the first answer stands.
                    if firstPass, Self.leftUntranslated(sentences, paragraph: p) { retry.append(p) }
                case .invalid(let reason):
                    onEvent(.log("\(p.id): 대응 검증 실패 (\(reason))"))
                    if sentences.contains(where: { !$0.ko.isEmpty }) { fallback[p.id] = sentences }
                    retry.append(p)
                }
            }
            return retry
        }

        var firstPass = true
        var retry = try await attempt(batch)
        firstPass = false
        if !retry.isEmpty {
            retry = try await attempt(retry)
        }
        for p in retry where results[p.id] == nil {
            if let sentences = fallback[p.id] {
                // Keep the translation, drop sentence-level alignment.
                let flattened = sentences.map { TranslatedSentence(src: [], ko: $0.ko) }
                results[p.id] = done(p, flattened, .paragraph)
            } else {
                results[p.id] = failed(p)
            }
        }
        return (batch.compactMap { results[$0.id] }, results.values.contains { $0.status == .done } ? nil : callError)
    }
}
