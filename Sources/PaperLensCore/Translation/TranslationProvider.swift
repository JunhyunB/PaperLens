import Foundation

public struct ProviderHealth: Sendable, Hashable {
    public var installed: Bool
    public var executablePath: String?
    public var version: String?
    /// nil = unknown (not checked)
    public var authenticated: Bool?
    public var message: String?

    public init(installed: Bool, executablePath: String? = nil, version: String? = nil, authenticated: Bool? = nil, message: String? = nil) {
        self.installed = installed
        self.executablePath = executablePath
        self.version = version
        self.authenticated = authenticated
        self.message = message
    }
}

public enum TranslationError: Error, LocalizedError, Sendable {
    case cliNotFound(String)
    case timeout(TimeInterval)
    case authExpired(String)
    /// The usage limit of the plan is used up. `until`: when it is filled again, when the tool says so.
    case limitReached(until: Date?, detail: String)
    /// The servers are busy or out of reach: the same call may well succeed later.
    case busy(String)
    case cliFailed(code: Int32, detail: String)
    case invalidOutput(String)
    case cancelled

    public var code: String {
        switch self {
        case .cliNotFound: return "CLI_NOT_FOUND"
        case .timeout: return "TIMEOUT"
        case .authExpired: return "AUTH_EXPIRED"
        case .limitReached: return "USAGE_LIMIT"
        case .busy: return "BUSY"
        case .cliFailed: return "CLI_ERROR"
        case .invalidOutput: return "INVALID_OUTPUT"
        case .cancelled: return "CANCELLED"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .cliNotFound(let name): return L("\(name) was not found. Set its location in the settings.")
        case .timeout(let t): return L("The call did not finish within \(Int(t), "second").")
        case .authExpired(let s): return L("You need to sign in: \(s)")
        case .limitReached(_, let s): return L("The \(CallTrouble.limitName(s)) is used up: \(s)")
        case .busy(let s): return L("The servers are busy or out of reach: \(s)")
        case .cliFailed(let code, let detail): return L("CLI failed (exit \(code)): \(detail)")
        case .invalidOutput(let s): return L("Couldn't read the CLI output: \(s)")
        case .cancelled: return L("canceled")
        }
    }
}

public struct TranslationRequest: Sendable {
    public var paperTitle: String
    public var paragraphs: [Paragraph]
    public var language: TargetLanguage

    public init(paperTitle: String, paragraphs: [Paragraph], language: TargetLanguage = .ko) {
        self.paperTitle = paperTitle
        self.paragraphs = paragraphs
        self.language = language
    }
}

public struct ParagraphOutput: Sendable, Hashable {
    public var id: String
    public var sentences: [TranslatedSentence]

    public init(id: String, sentences: [TranslatedSentence]) {
        self.id = id
        self.sentences = sentences
    }
}

public protocol TranslationProvider: Sendable {
    /// "claude-cli" | "codex-cli"
    var id: String { get }
    var displayName: String { get }
    var model: String? { get }
    func healthCheck() async -> ProviderHealth
    /// One structured call: system instructions + user input, output constrained to the JSON schema.
    /// Returns the decoded JSON object.
    func completeJSON(instructions: String, input: String, schema: String) async throws -> Any
    func translate(_ request: TranslationRequest) async throws -> [ParagraphOutput]
}

extension TranslationProvider {
    public func translate(_ request: TranslationRequest) async throws -> [ParagraphOutput] {
        let object = try await completeJSON(instructions: TranslationPrompt.instructions(paperTitle: request.paperTitle, language: request.language),
                                            input: TranslationPrompt.input(request),
                                            schema: TranslationPrompt.outputSchema(for: request.language))
        guard let out = ProviderOutputParser.paragraphs(fromJSONObject: object) else {
            throw TranslationError.invalidOutput(L("the paragraphs field is missing"))
        }
        return out
    }
}

// MARK: - Shared output parsing

public enum ProviderOutputParser {
    /// Decodes `{ "paragraphs": [ { "id", "sentences": [ { "src", "ko" or "text" } ] } ] }` from a JSON object.
    public static func paragraphs(fromJSONObject object: Any) -> [ParagraphOutput]? {
        guard let dict = object as? [String: Any], let list = dict["paragraphs"] as? [[String: Any]] else { return nil }
        var out: [ParagraphOutput] = []
        for item in list {
            guard let id = item["id"] as? String else { continue }
            let sentences = (item["sentences"] as? [[String: Any]] ?? []).compactMap { s -> TranslatedSentence? in
                guard let ko = (s["ko"] ?? s["text"]) as? String else { return nil }
                let src: [String]
                if let arr = s["src"] as? [String] { src = arr }
                else if let arr = s["src"] as? [Any] { src = arr.map { "\($0)" } }
                else if let single = s["src"] as? String { src = [single] }
                else { src = [] }
                return TranslatedSentence(src: src, ko: ko)
            }
            out.append(ParagraphOutput(id: id, sentences: sentences))
        }
        return out
    }

    /// Finds the first JSON object in free text (handles ``` fences and leading prose).
    public static func firstJSONObject(in text: String) -> Any? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) { return obj }
        var stripped = trimmed
        if let fence = stripped.range(of: "```json") ?? stripped.range(of: "```") {
            stripped = String(stripped[fence.upperBound...])
            if let end = stripped.range(of: "```") { stripped = String(stripped[..<end.lowerBound]) }
            if let data = stripped.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) { return obj }
        }
        // Scan for a balanced {...} that parses.
        let chars = Array(trimmed.utf8)
        var starts: [Int] = []
        for (i, c) in chars.enumerated() where c == UInt8(ascii: "{") { starts.append(i) }
        for start in starts.prefix(20) {
            var depth = 0
            var inString = false
            var escaped = false
            for i in start..<chars.count {
                let c = chars[i]
                if inString {
                    if escaped { escaped = false }
                    else if c == UInt8(ascii: "\\") { escaped = true }
                    else if c == UInt8(ascii: "\"") { inString = false }
                    continue
                }
                if c == UInt8(ascii: "\"") { inString = true }
                else if c == UInt8(ascii: "{") { depth += 1 }
                else if c == UInt8(ascii: "}") {
                    depth -= 1
                    if depth == 0 {
                        let slice = Data(chars[start...i])
                        if let obj = try? JSONSerialization.jsonObject(with: slice) { return obj }
                        break
                    }
                }
            }
        }
        return nil
    }
}
