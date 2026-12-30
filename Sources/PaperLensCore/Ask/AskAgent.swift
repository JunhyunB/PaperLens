import Foundation

/// The agents a reader can ask. Each is a CLI the user is already signed in to; none of them may touch files.
public enum AskAgent: String, CaseIterable, Codable, Identifiable, Sendable {
    case claude, codex, antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    public var command: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .antigravity: return "agy"
        }
    }

    /// The maker's own mark (Logos/README.md says where each comes from).
    public var logo: URL? {
        let name = switch self { case .claude: "claude.svg"; case .codex: "openai.svg"; case .antigravity: "antigravity.png" }
        return Bundle.module.url(forResource: "Logos", withExtension: nil)?.appendingPathComponent(name)
    }

    /// Rules for this run only; the user's own Antigravity settings are not changed. Without them it may
    /// write files, and its `plan` mode answers a question with an implementation_plan.md.
    static let antigravitySettings = """
    {"permissions":{"deny":["read_file(*)","write_file(*)","command(*)","read_url(*)","execute_url(*)","download_url(*)","mcp(*)"]}}
    """

    struct Invocation: Equatable {
        var arguments: [String]
        var stdin: String
    }

    /// One question. `session` continues an earlier conversation of the same agent, also with another model or effort.
    /// Antigravity gets no effort: its model names carry the level. `instructions`: a file with the system text, for Codex.
    /// `pictures`: PNG files to look at (Claude and Codex); `after`: what follows them. `keeps`: the tool stores the conversation.
    func invocation(system: String, prompt: String, session: String?, model: String?, effort: String?, instructions: URL? = nil, pictures: [URL] = [], after: String? = nil, keeps: Bool = true) -> Invocation {
        let model = model.flatMap { $0.isEmpty ? nil : $0 }, effort = effort.flatMap { $0.isEmpty ? nil : $0 }
        switch self {
        case .claude:
            // No user settings, hooks, MCP servers or tools: the paper text comes from the web.
            var args = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                        "--tools", "", "--setting-sources", "project", "--strict-mcp-config", "--system-prompt", system]
            if let model { args += ["--model", model] }
            if let effort { args += ["--effort", effort] }
            if let session { args += ["--resume", session] }
            if !keeps { args.append("--no-session-persistence") }
            if pictures.isEmpty { return Invocation(arguments: args, stdin: prompt + (after.map { "\n\n" + $0 } ?? "")) }
            var content: [[String: Any]] = [["type": "text", "text": prompt]]
            for p in pictures {
                guard let data = try? Data(contentsOf: p) else { continue }
                content.append(["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": data.base64EncodedString()]])
            }
            if let after { content.append(["type": "text", "text": after]) }
            let line = try? JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": content]], options: [.withoutEscapingSlashes])
            return Invocation(arguments: args + ["--input-format", "stream-json"], stdin: String(decoding: line ?? Data(), as: UTF8.self) + "\n")
        case .codex:
            var args = ["exec"]
            if session != nil { args.append("resume") }
            args += ["--json", "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check"]
            if !keeps { args.append("--ephemeral") }
            // -i takes every word up to the next option.
            for p in pictures { args += ["-i", p.path] }
            args += ["-c", "sandbox_mode=\"read-only\""]
            // Our text instead of the instructions for coding, and nothing about plugins, apps and skills.
            if let path = instructions?.path, let quoted = try? JSONEncoder().encode(path) {
                args += ["-c", "model_instructions_file=" + String(decoding: quoted, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")]
            }
            for off in ["features.plugins", "features.apps", "include_apps_instructions", "include_permissions_instructions", "skills.include_instructions"] {
                args += ["-c", off + "=false"]
            }
            if let model { args += ["-m", model] }
            if let effort { args += ["-c", "model_reasoning_effort=\"\(effort)\""] }
            if let session { args.append(session) }
            args.append("-")
            return Invocation(arguments: args, stdin: (session == nil ? system + "\n\n" + prompt : prompt) + (after.map { "\n\n" + $0 } ?? ""))
        case .antigravity:
            var args = ["--settings", Self.antigravitySettings, "--sandbox",
                        "--input-format", "stream-json", "--output-format", "stream-json"]
            if let model { args += ["--model", model] }
            if let session { args += ["--conversation", session] }
            let text = session == nil ? system + "\n\n" + prompt : prompt
            let line = try? JSONSerialization.data(withJSONObject: ["event": "user", "message": ["content": text]], options: [.withoutEscapingSlashes])
            return Invocation(arguments: args, stdin: String(decoding: line ?? Data(), as: UTF8.self) + "\n")
        }
    }
}

/// Reads the line-by-line JSON each CLI prints while it answers.
struct AskStreamParser {
    enum Event: Equatable {
        case delta(String)
        /// The whole answer so far (replaces what the deltas added up to).
        case text(String)
    }

    let agent: AskAgent
    private(set) var sessionID: String?
    /// The model that answers, in the tool's words. Only Claude says.
    private(set) var model: String?
    private(set) var answer = ""
    private(set) var failure: String?
    private(set) var finished = false

    init(agent: AskAgent) { self.agent = agent }

    mutating func consume(_ line: String) -> Event? {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
        switch agent {
        case .claude: return claude(o)
        case .codex: return codex(o)
        case .antigravity: return antigravity(o)
        }
    }

    private mutating func add(_ text: String) -> Event? {
        guard !text.isEmpty else { return nil }
        answer += text
        return .delta(text)
    }

    private mutating func replace(_ text: String) -> Event? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != answer else { return nil }
        answer = t
        return .text(t)
    }

    private mutating func claude(_ o: [String: Any]) -> Event? {
        if let id = o["session_id"] as? String { sessionID = id }
        switch o["type"] as? String {
        case "system":
            if o["subtype"] as? String == "init", let m = o["model"] as? String, !m.isEmpty { model = m }
            return nil
        case "stream_event":
            guard let e = o["event"] as? [String: Any], e["type"] as? String == "content_block_delta",
                  let d = e["delta"] as? [String: Any], d["type"] as? String == "text_delta" else { return nil }
            return add(d["text"] as? String ?? "")
        case "result":
            finished = true
            let text = o["result"] as? String ?? ""
            if o["is_error"] as? Bool == true {
                failure = text.isEmpty ? (o["errors"] as? [String])?.joined(separator: " ") ?? L("unknown error") : text
                return nil
            }
            return replace(text)
        default: return nil
        }
    }

    private mutating func codex(_ o: [String: Any]) -> Event? {
        switch o["type"] as? String {
        case "thread.started": sessionID = o["thread_id"] as? String; return nil
        case "item.completed":
            // Config warnings arrive as items of type "error"; only agent messages matter here.
            guard let item = o["item"] as? [String: Any], item["type"] as? String == "agent_message" else { return nil }
            return replace(item["text"] as? String ?? "")
        case "turn.completed": finished = true; return nil
        case "turn.failed": failure = (o["error"] as? [String: Any])?["message"] as? String ?? L("unknown error"); return nil
        case "error": failure = o["message"] as? String ?? L("unknown error"); return nil
        default: return nil
        }
    }

    private mutating func antigravity(_ o: [String: Any]) -> Event? {
        if let id = o["conversation_id"] as? String, !id.isEmpty { sessionID = id }
        switch o["event"] as? String {
        case "step_update":
            guard let s = o["step_update"] as? [String: Any], s["step_type"] as? String == "agent_response" else { return nil }
            return add(s["text_delta"] as? String ?? "")
        case "result":
            finished = true
            guard let r = o["result"] as? [String: Any] else { return nil }
            if r["status"] as? String != "SUCCESS" { failure = r["error"] as? String ?? L("unknown error"); return nil }
            return replace(r["response"] as? String ?? "")
        default: return nil
        }
    }
}

public enum AskError: LocalizedError, Equatable {
    case notInstalled(AskAgent)
    case signIn(AskAgent)
    case failed(AskAgent, String)
    case noAnswer(AskAgent)
    case timeout(TimeInterval)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let a): return L("\(a.displayName) was not found. Check that the \(a.command) command works in Terminal.")
        case .signIn(let a): return L("You need to sign in to \(a.displayName).")
        case .failed(let a, let m): return L("\(a.displayName) error: \(m)")
        case .noAnswer(let a): return L("\(a.displayName) sent an empty answer. Please ask again.")
        case .timeout(let t): return L("The answer did not finish within \(Int(t), "second").")
        }
    }
}

public struct AskOptions: Sendable {
    public var model: String?
    public var effort: String?
    public var executable: String?
    public var timeout: TimeInterval
    /// What the answer is written in.
    public var language: TargetLanguage

    public init(model: String? = nil, effort: String? = nil, executable: String? = nil, timeout: TimeInterval = 300, language: TargetLanguage = .ko) {
        self.model = model; self.effort = effort; self.executable = executable; self.timeout = timeout; self.language = language
    }
}

public struct AskAnswer: Sendable {
    public var text: String
    public var sessionID: String?
    /// The model the tool says it used (Claude only).
    public var model: String?
}

public enum AskRunner {
    /// Asks one question and streams the answer; `onText` gets the whole answer so far. `quotes`: places in the paper that were added to it.
    /// `workDirectory` must stay the same between questions: Claude looks sessions up by directory.
    public static func ask(_ agent: AskAgent, conversation: Conversation, question: String, quotes: [NoteAnchor] = [], document: PaperDocument,
                           options: AskOptions = AskOptions(), workDirectory: URL,
                           onText: @escaping @Sendable (String) -> Void) async throws -> AskAnswer {
        let session = conversation.sessionAgent == agent.rawValue ? conversation.sessionID : nil
        if let session {
            do {
                return try await run(agent, prompt: AskPrompt.next(document: document, question: question, quotes: quotes, language: options.language), session: session, options: options, workDirectory: workDirectory, onText: onText)
            } catch AskError.failed {
                // The CLI no longer has that session: start over with the conversation written out.
                try Task.checkCancellation()
            }
        }
        let prompt = AskPrompt.first(document: document, conversation: conversation, question: question, quotes: quotes, language: options.language)
        return try await run(agent, prompt: prompt, session: nil, options: options, workDirectory: workDirectory, onText: onText)
    }

    /// One text written to our own instructions (`system`), with pictures to look at and `after` them the rest of the request.
    /// The tool keeps no record of it: the pictures would pile up in its history.
    public static func write(_ agent: AskAgent, system: String, prompt: String, pictures: [URL] = [], after: String? = nil,
                             options: AskOptions, workDirectory: URL, onText: @escaping @Sendable (String) -> Void = { _ in }) async throws -> AskAnswer {
        try await run(agent, system: system, prompt: prompt, session: nil, pictures: pictures, after: after, keeps: false, options: options, workDirectory: workDirectory, onText: onText)
    }

    private final class Stream: @unchecked Sendable {
        private let lock = NSLock()
        private var parser: AskStreamParser
        init(_ agent: AskAgent) { parser = AskStreamParser(agent: agent) }
        func consume(_ line: String) -> String? {
            lock.lock(); defer { lock.unlock() }
            return parser.consume(line) == nil ? nil : parser.answer
        }
        var state: AskStreamParser { lock.lock(); defer { lock.unlock() }; return parser }
    }

    private static func run(_ agent: AskAgent, system: String? = nil, prompt: String, session: String?, pictures: [URL] = [], after: String? = nil, keeps: Bool = true, options: AskOptions, workDirectory: URL,
                            onText: @escaping @Sendable (String) -> Void) async throws -> AskAnswer {
        let system = system ?? AskPrompt.system(for: options.language)
        guard let exe = CLILocator.find(agent.command, override: options.executable) else { throw AskError.notInstalled(agent) }
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        var instructions: URL?
        if agent == .codex {
            let file = workDirectory.appendingPathComponent("instructions.md")
            try system.write(to: file, atomically: true, encoding: .utf8)
            try AskPrompt.codexFolderRules(for: options.language).write(to: workDirectory.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
            instructions = file
        }
        let call = agent.invocation(system: system, prompt: prompt, session: session, model: options.model, effort: options.effort, instructions: instructions, pictures: pictures, after: after, keeps: keeps)
        let stream = Stream(agent)
        let result: CLIResult
        do {
            result = try await CLIRunner.run(executable: exe, arguments: call.arguments, stdin: call.stdin,
                                             workingDirectory: workDirectory, timeout: options.timeout,
                                             onStdoutLine: { line in if let text = stream.consume(line) { onText(text) } })
        } catch TranslationError.cancelled { throw CancellationError() }
        if result.timedOut { throw AskError.timeout(options.timeout) }
        let state = stream.state
        let detail = state.failure ?? (result.exitCode == 0 ? nil : result.stderr)
        if let detail, state.failure != nil || state.answer.isEmpty {
            if CLIAccount.looksSignedOut(detail + result.stderr) { throw AskError.signIn(agent) }
            throw AskError.failed(agent, String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
        }
        let text = state.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AskError.noAnswer(agent) }
        return AskAnswer(text: text, sessionID: state.sessionID, model: state.model)
    }
}
