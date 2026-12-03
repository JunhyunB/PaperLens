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

    public init() {}
}

public enum TranslationEvent: Sendable {
    case started(total: Int, batches: Int)
    case batchStarted(ids: [String])
    case paragraphUpdated(TranslatedParagraph)
    case batchFinished(ids: [String], seconds: Double)
    case batchFailed(ids: [String], error: String)
    case finished(PaperDocument.Progress)
    case log(String)
}

/// Translates the pending paragraphs of a document, saving after every batch so work can resume.
public actor TranslationRunner {
    /// Called at the start of every batch, so settings changed mid-run apply to the next batch.
    private let providerFactory: @Sendable () -> any TranslationProvider
    private let directory: URL
    private var document: PaperDocument

    public init(document: PaperDocument, directory: URL, provider: any TranslationProvider) {
        self.init(document: document, directory: directory, providerFactory: { provider })
    }

    public init(document: PaperDocument, directory: URL, providerFactory: @escaping @Sendable () -> any TranslationProvider) {
        self.document = document
        self.directory = directory
        self.providerFactory = providerFactory
    }

    public var current: PaperDocument { document }

    public func run(options: TranslationOptions = TranslationOptions(),
                    onEvent: @escaping @Sendable (TranslationEvent) -> Void) async throws -> PaperDocument {
        var pending = document.pendingParagraphs(promptVersion: options.promptVersion, retryFailed: options.retryFailed, force: options.force)
        if let only = options.onlyParagraphIDs { pending = pending.filter { only.contains($0.id) } }
        if let limit = options.limit { pending = Array(pending.prefix(limit)) }
        let batches = Batcher.batches(pending, maxParagraphs: options.maxParagraphsPerBatch, maxCharacters: options.maxCharactersPerBatch)
        onEvent(.started(total: pending.count, batches: batches.count))
        guard !batches.isEmpty else {
            onEvent(.finished(document.progress))
            return document
        }

        let title = document.paper.title.text
        let providerFactory = self.providerFactory
        let promptVersion = options.promptVersion

        try await withThrowingTaskGroup(of: Void.self) { group in
            var iterator = batches.makeIterator()
            var running = 0
            func launch(_ batch: [Paragraph]) {
                group.addTask {
                    try Task.checkCancellation()
                    let ids = batch.map(\.id)
                    onEvent(.batchStarted(ids: ids))
                    let started = Date()
                    let provider = providerFactory()
                    let results = await Self.translateBatch(batch, title: title, provider: provider, promptVersion: promptVersion, onEvent: onEvent)
                    try Task.checkCancellation()
                    await self.apply(results)
                    for r in results { onEvent(.paragraphUpdated(r)) }
                    onEvent(.batchFinished(ids: ids, seconds: Date().timeIntervalSince(started)))
                }
            }
            while running < max(1, options.concurrency), let next = iterator.next() { launch(next); running += 1 }
            while try await group.next() != nil {
                if let next = iterator.next() { launch(next) }
            }
        }
        onEvent(.finished(document.progress))
        return document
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

    nonisolated static func translateBatch(_ batch: [Paragraph], title: String, provider: any TranslationProvider,
                                           promptVersion: String, onEvent: @Sendable (TranslationEvent) -> Void) async -> [TranslatedParagraph] {
        func failed(_ p: Paragraph, _ code: String) -> TranslatedParagraph {
            TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .failed, alignment: .paragraph,
                                sentences: [], provider: provider.id, model: provider.model, promptVersion: promptVersion, error: code)
        }
        func done(_ p: Paragraph, _ sentences: [TranslatedSentence], _ alignment: AlignmentLevel) -> TranslatedParagraph {
            TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .done, alignment: alignment,
                                sentences: sentences, provider: provider.id, model: provider.model, promptVersion: promptVersion)
        }

        var results: [String: TranslatedParagraph] = [:]
        var fallback: [String: [TranslatedSentence]] = [:]

        func attempt(_ paragraphs: [Paragraph]) async -> [Paragraph] {
            // Returns the paragraphs that still need another try.
            let outputs: [ParagraphOutput]
            do {
                outputs = try await provider.translate(TranslationRequest(paperTitle: title, paragraphs: paragraphs))
            } catch let error as TranslationError {
                onEvent(.batchFailed(ids: paragraphs.map(\.id), error: error.localizedDescription))
                for p in paragraphs { results[p.id] = failed(p, error.code) }
                return []
            } catch {
                onEvent(.batchFailed(ids: paragraphs.map(\.id), error: error.localizedDescription))
                for p in paragraphs { results[p.id] = failed(p, "CLI_ERROR") }
                return []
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
        var retry = await attempt(batch)
        firstPass = false
        if !retry.isEmpty {
            retry = await attempt(retry)
        }
        for p in retry where results[p.id] == nil {
            if let sentences = fallback[p.id] {
                // Keep the translation, drop sentence-level alignment.
                let flattened = sentences.map { TranslatedSentence(src: [], ko: $0.ko) }
                results[p.id] = done(p, flattened, .paragraph)
            } else {
                results[p.id] = failed(p, "MISSING_OUTPUT")
            }
        }
        return batch.compactMap { results[$0.id] }
    }
}
