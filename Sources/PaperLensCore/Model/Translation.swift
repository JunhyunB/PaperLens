import Foundation

public struct TranslatedSentence: Codable, Hashable, Sendable {
    /// Source sentence ids this translated sentence covers (n:m alignment).
    public var src: [String]
    public var ko: String

    public init(src: [String], ko: String) {
        self.src = src
        self.ko = ko
    }
}

public enum TranslationStatus: String, Codable, Sendable {
    case done
    case failed
}

public enum AlignmentLevel: String, Codable, Sendable {
    /// Sentence ids validated: hover works per sentence.
    case sentence
    /// Validation failed: hover highlights the whole paragraph pair.
    case paragraph
}

public struct TranslatedParagraph: Codable, Hashable, Sendable {
    public var paragraphId: String
    /// sha256 of the source paragraph text. Mismatch means the source changed.
    public var sourceHash: String
    public var status: TranslationStatus
    public var alignment: AlignmentLevel
    public var sentences: [TranslatedSentence]
    public var provider: String
    public var model: String?
    public var promptVersion: String
    /// A short code: "TIMEOUT", "CLI_ERROR", ...
    public var error: String?
    /// What went wrong, in a sentence with the tool's own words. Missing in files from before 2026-12-25.
    public var errorDetail: String?
    public var updatedAt: Date

    public init(paragraphId: String, sourceHash: String, status: TranslationStatus, alignment: AlignmentLevel,
                sentences: [TranslatedSentence], provider: String, model: String?, promptVersion: String,
                error: String? = nil, errorDetail: String? = nil, updatedAt: Date = Date()) {
        self.paragraphId = paragraphId
        self.sourceHash = sourceHash
        self.status = status
        self.alignment = alignment
        self.sentences = sentences
        self.provider = provider
        self.model = model
        self.promptVersion = promptVersion
        self.error = error
        self.errorDetail = errorDetail
        self.updatedAt = updatedAt
    }

    public var text: String { sentences.map(\.ko).joined(separator: " ") }
}

public struct Translation: Codable, Hashable, Sendable {
    public var targetLanguage: String
    /// Keyed by paragraph id.
    public var paragraphs: [String: TranslatedParagraph]

    public init(targetLanguage: String = "ko", paragraphs: [String: TranslatedParagraph] = [:]) {
        self.targetLanguage = targetLanguage
        self.paragraphs = paragraphs
    }
}

/// The single file the app and reader consume: `translation.json`.
public struct PaperDocument: Codable, Hashable, Sendable {
    public var paper: Paper
    public var translation: Translation

    public init(paper: Paper, translation: Translation = Translation()) {
        self.paper = paper
        self.translation = translation
    }

    public static let fileName = "translation.json"
    public static let figuresDirectoryName = "figures"

    public static func load(from directory: URL) throws -> PaperDocument {
        let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
        return try JSONCoding.decoder.decode(PaperDocument.self, from: data)
    }

    public func save(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONCoding.encoder.encode(self)
        let target = directory.appendingPathComponent(Self.fileName)
        let tmp = directory.appendingPathComponent(".\(Self.fileName).tmp")
        try data.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: tmp)
    }

    // MARK: Progress helpers

    public struct Progress: Hashable, Sendable {
        public var total: Int
        public var done: Int
        public var failed: Int
        public var pending: Int { total - done - failed }
        public var fraction: Double { total == 0 ? 1 : Double(done) / Double(total) }
    }

    public var progress: Progress {
        let all = paper.translatableParagraphs()
        var done = 0, failed = 0
        for p in all {
            guard let t = translation.paragraphs[p.id] else { continue }
            if t.status == .done, t.sourceHash == Hashing.sha256(p.text) { done += 1 }
            else if t.status == .failed { failed += 1 }
        }
        return Progress(total: all.count, done: done, failed: failed)
    }

    /// Paragraphs that still need translation under the given prompt version. `force` returns all of them.
    public func pendingParagraphs(promptVersion: String, retryFailed: Bool = true, force: Bool = false) -> [Paragraph] {
        paper.translatableParagraphs().filter { p in
            if force { return true }
            guard let t = translation.paragraphs[p.id] else { return true }
            if t.sourceHash != Hashing.sha256(p.text) { return true }
            if t.promptVersion != promptVersion { return true }
            if t.status == .failed { return retryFailed }
            return false
        }
    }
}

public enum JSONCoding {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
