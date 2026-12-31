import Foundation

/// For PDF-fallback papers: finds paragraphs whose math was garbled by text extraction, asks the
/// model to rewrite the math as LaTeX ($...$), then converts it into the same ⟦m12⟧ placeholders
/// the arXiv HTML path produces. Translation and rendering then work unchanged.
public enum MathRestorer {
    public static let version = "mr-1"

    public static let outputSchemaJSON = """
    {"type":"object","additionalProperties":false,"required":["paragraphs"],"properties":{"paragraphs":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["id","text"],"properties":{"id":{"type":"string"},"text":{"type":"string"}}}}}}
    """

    public static func instructions(paperTitle: String) -> String {
        """
        You are repairing text extracted from the PDF of a machine learning paper titled "\(paperTitle)". \
        The extraction destroyed mathematical notation: superscripts and subscripts were flattened \
        ("h(l−1) m" was "h^{(l-1)}_m"), fractions and radicals were linearized ("QKT √dk" was "QK^{T}/\\sqrt{d_k}"), \
        and symbols or spacing were lost.

        INPUT is a JSON object {"paragraphs":[{"id":"p3","text":"..."}]}.
        OUTPUT must be ONLY a JSON object with the same shape: {"paragraphs":[{"id":"p3","text":"..."}]}.

        Rules
        1. Rewrite each paragraph so that every mathematical expression, variable, or symbol is valid LaTeX wrapped in $...$. Use $$...$$ only for an expression that clearly stood alone as a displayed equation (often followed by a number like (3)).
        2. Keep all prose exactly as written: same words, same order, same sentence boundaries, same citations and numbers. Change only the mathematical parts.
        3. Reconstruct superscripts, subscripts, fractions, roots, norms, sets and operators from context and from standard notation in this field. If you cannot tell what an expression was, keep the characters you see, inside $...$, without inventing new symbols.
        4. Single-letter variables in prose ("the layer l", "position m") also become $l$, $m$.
        5. Do not translate, shorten, summarize, or add commentary.
        """
    }

    // MARK: - Candidate detection

    private static let signals: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: "[−×÷∑∏∫√∂∇∆∈∉⊂⊆∪∩≈≤≥≠→←↔⟨⟩‖∞∀∃⊤⊥∘⊗⊕±]"),
        try! NSRegularExpression(pattern: "[α-ωΑ-Ω]"),
        try! NSRegularExpression(pattern: "[A-Za-z)\\]}] ?= ?[A-Za-z(\\[{\\d]"),
        try! NSRegularExpression(pattern: "\\b[A-Za-z]{1,2}\\d\\b|\\b[a-zA-Z]\\([a-z0-9−-]{1,6}\\)|[²³¹⁰-⁹₀-₉]|\\^|_\\{"),
        try! NSRegularExpression(pattern: "\\b(softmax|argmax|argmin|exp|log|sigmoid|ReLU|GELU|tanh|LayerNorm|RMSNorm)\\s*\\("),
        try! NSRegularExpression(pattern: "\\{[^}]{1,60}\\}|\\|\\|"),
    ]

    /// Heuristic: a math symbol or Greek letter, or at least two weaker kinds of residue.
    public static func looksMathy(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        var strong = 0, weak = 0
        for (i, re) in signals.enumerated() where re.firstMatch(in: text, range: range) != nil {
            if i < 2 { strong += 1 } else { weak += 1 }
        }
        return strong >= 1 || weak >= 2
    }

    /// The phi and epsilon of most papers, and the letters of fonts with signs of their own for formulas.
    private static let otherLetters = try! NSRegularExpression(pattern: "[ϑϕϖϰϱϵ\\x{1D400}-\\x{1D7FF}]")

    /// Text that shows by itself that formulas were in it. A few words with a sign among them are a label.
    static func showsMath(_ text: String) -> Bool {
        text.split(separator: " ").count >= 8 && (looksMathy(text) || otherLetters.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil)
    }

    /// Paragraphs worth sending (body text, captions, list items; not the title, and short headings only with an index in them).
    public static func candidates(in document: PaperDocument, includeRestored: Bool = false) -> [Paragraph] {
        let paper = document.paper
        let restored = Set(paper.meta.restoredMath ?? []), hidden = Set(paper.meta.hiddenMath ?? [])
        return paper.translatableParagraphs().filter { p in
            if p.id == paper.title.id { return false }
            if !includeRestored, restored.contains(p.id) { return false }
            let text = p.text
            if MathPlaceholder.ids(in: text).count > 0 { return false }   // already structured math
            return showsMath(text) || hidden.contains(p.id)
        }
    }

    // MARK: - Applying model output

    /// `$$...$$` (group 1) or `$...$` (group 2), in textual order.
    private static let anyMath = try! NSRegularExpression(pattern: "\\$\\$(.+?)\\$\\$|\\$([^$\\n]+?)\\$", options: [.dotMatchesLineSeparators])
    private static let tagMacro = try! NSRegularExpression(pattern: "\\\\tag\\*?\\{([^}]*)\\}")

    /// `\tag{n}` is display-only in KaTeX: strip it and return the number to show after the formula.
    static func splitTag(_ latex: String) -> (String, String?) {
        guard let m = tagMacro.firstMatch(in: latex, range: NSRange(latex.startIndex..., in: latex)),
              let whole = Range(m.range, in: latex), let inner = Range(m.range(at: 1), in: latex) else { return (latex, nil) }
        var stripped = latex
        let number = String(latex[inner]).trimmingCharacters(in: .whitespaces)
        stripped.removeSubrange(whole)
        return (TextNormalizer.collapseWhitespace(stripped).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;")), number.isEmpty ? nil : number)
    }

    public enum ApplyResult: Equatable, Sendable {
        case applied(placeholders: Int)
        case rejected(String)
    }

    /// Converts `$...$` in the restored text to placeholders, re-splits sentences, and swaps the
    /// paragraph into the paper. Rejects output that lost prose or contains no math.
    public static func apply(restoredText raw: String, to paragraph: Paragraph, in paper: inout Paper) -> ApplyResult {
        let restored = TextNormalizer.collapseWhitespace(raw)
        guard restored.contains("$") else { return .rejected("no math markers") }
        let original = paragraph.text
        let ratio = Double(restored.count) / Double(max(1, original.count))
        guard ratio > 0.6, ratio < 2.2 else { return .rejected("length ratio \(String(format: "%.2f", ratio))") }

        var nextIndex = (paper.inlineMath.keys.compactMap { Int($0.dropFirst()) }.max() ?? 0) + 1
        var newMath: [String: String] = [:]
        var text = restored

        // Assign ids in reading order, then replace from the end so ranges stay valid.
        var replacements: [(Range<String.Index>, String)] = []
        for m in anyMath.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let innerRange = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
            guard let whole = Range(m.range, in: text), let inner = Range(innerRange, in: text) else { continue }
            let (latex, tag) = splitTag(TextNormalizer.collapseWhitespace(String(text[inner])))
            guard !latex.isEmpty else { continue }
            let id = "m\(nextIndex)"
            nextIndex += 1
            newMath[id] = latex
            replacements.append((whole, MathPlaceholder.make(id) + (tag.map { " (\($0))" } ?? "")))
        }
        for (range, replacement) in replacements.reversed() { text.replaceSubrange(range, with: replacement) }
        guard !newMath.isEmpty else { return .rejected("no math extracted") }

        // Prose outside math must survive: compare alphabetic word counts loosely.
        let originalWords = wordCount(original)
        let restoredWords = wordCount(text.replacingOccurrences(of: "⟦m\\d+⟧", with: " ", options: .regularExpression))
        if restoredWords < Int(Double(originalWords) * 0.5) { return .rejected("prose lost (\(restoredWords)/\(originalWords) words)") }

        let pieces = SentenceSplitter().split(text)
        guard !pieces.isEmpty else { return .rejected("empty after split") }
        var updated = paragraph
        updated.sentences = pieces.enumerated().map { Sentence(id: "\(paragraph.id)-s\($0.offset + 1)", text: $0.element) }
        guard paper.replaceParagraph(updated) else { return .rejected("paragraph not found") }
        for (k, v) in newMath { paper.inlineMath[k] = v }
        var restoredIDs = paper.meta.restoredMath ?? []
        if !restoredIDs.contains(paragraph.id) { restoredIDs.append(paragraph.id) }
        paper.meta.restoredMath = restoredIDs
        return .applied(placeholders: newMath.count)
    }

    static func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 3 }.count
    }
}

// MARK: - Runner

public struct RestorationOptions: Sendable {
    public var concurrency = 2
    public var maxParagraphsPerBatch = 8
    public var maxCharactersPerBatch = 6000
    public var limit: Int? = nil
    public var includeRestored = false
    /// See `TranslationOptions.place`.
    public var place = 1
    public init() {}
}

public enum RestorationEvent: Sendable {
    case started(total: Int, batches: Int)
    case batchStarted(ids: [String])
    case batchFinished(applied: [String], rejected: [(String, String)], seconds: Double)
    case batchFailed(ids: [String], error: String)
    case finished(applied: Int, total: Int)
}

/// Runs math restoration over candidate paragraphs, saving after every batch.
public actor MathRestorationRunner {
    private let providerFactory: @Sendable () -> any TranslationProvider
    private let queue: CallQueue
    private let directory: URL
    private var document: PaperDocument

    public init(document: PaperDocument, directory: URL, queue: CallQueue = CallQueue(limit: 64),
                providerFactory: @escaping @Sendable () -> any TranslationProvider) {
        self.document = document
        self.directory = directory
        self.queue = queue
        self.providerFactory = providerFactory
    }

    public func run(options: RestorationOptions = RestorationOptions(),
                    onEvent: @escaping @Sendable (RestorationEvent) -> Void) async throws -> PaperDocument {
        var candidates = MathRestorer.candidates(in: document, includeRestored: options.includeRestored)
        if let limit = options.limit { candidates = Array(candidates.prefix(limit)) }
        let batches = Batcher.batches(candidates, maxParagraphs: options.maxParagraphsPerBatch, maxCharacters: options.maxCharactersPerBatch)
        onEvent(.started(total: candidates.count, batches: batches.count))
        guard !batches.isEmpty else {
            onEvent(.finished(applied: 0, total: 0))
            return document
        }
        let title = document.paper.title.text
        let providerFactory = self.providerFactory
        let queue = self.queue
        let place = options.place
        var appliedCount = 0

        try await withThrowingTaskGroup(of: [String: String]?.self) { group in
            var iterator = batches.makeIterator()
            var running = 0
            var pendingBatches: [[Paragraph]] = []
            func launch(_ batch: [Paragraph]) {
                pendingBatches.append(batch)
                group.addTask {
                    try Task.checkCancellation()
                    let ids = batch.map(\.id)
                    let started = Date()
                    let input = Self.inputJSON(batch)
                    do {
                        let answer: [String: String]? = try await queue.run(place: place) {
                            onEvent(.batchStarted(ids: ids))
                            let object = try await providerFactory().completeJSON(instructions: MathRestorer.instructions(paperTitle: title),
                                                                                  input: "INPUT\n" + input,
                                                                                  schema: MathRestorer.outputSchemaJSON)
                            guard let dict = object as? [String: Any], let list = dict["paragraphs"] as? [[String: Any]] else { return nil }
                            var out: [String: String] = [:]
                            for item in list {
                                if let id = item["id"] as? String, let text = item["text"] as? String { out[id] = text }
                            }
                            return out
                        }
                        guard var out = answer else {
                            onEvent(.batchFailed(ids: ids, error: L("no paragraphs in the output")))
                            return nil
                        }
                        out["__seconds"] = String(Date().timeIntervalSince(started))
                        return out
                    } catch {
                        if TranslationRunner.endsTheRun(error) { throw error }
                        onEvent(.batchFailed(ids: ids, error: error.localizedDescription))
                        return nil
                    }
                }
            }
            while running < max(1, options.concurrency), let next = iterator.next() { launch(next); running += 1 }
            while let result = try await group.next() {
                if let result {
                    let seconds = Double(result["__seconds"] ?? "") ?? 0
                    let (applied, rejected) = apply(result)
                    appliedCount += applied.count
                    onEvent(.batchFinished(applied: applied, rejected: rejected, seconds: seconds))
                }
                if let next = iterator.next() { launch(next) }
            }
        }
        onEvent(.finished(applied: appliedCount, total: candidates.count))
        return document
    }

    private func apply(_ outputs: [String: String]) -> ([String], [(String, String)]) {
        var applied: [String] = []
        var rejected: [(String, String)] = []
        for (id, text) in outputs where id != "__seconds" {
            guard let paragraph = document.paper.paragraph(id: id) else { continue }
            switch MathRestorer.apply(restoredText: text, to: paragraph, in: &document.paper) {
            case .applied: applied.append(id)
            case .rejected(let why): rejected.append((id, why))
            }
        }
        if !applied.isEmpty { try? document.save(to: directory) }
        return (applied, rejected)
    }

    nonisolated static func inputJSON(_ paragraphs: [Paragraph]) -> String {
        let payload: [[String: Any]] = paragraphs.map { ["id": $0.id, "text": $0.text] }
        let data = (try? JSONSerialization.data(withJSONObject: ["paragraphs": payload], options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
