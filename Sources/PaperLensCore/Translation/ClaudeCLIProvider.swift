import Foundation

/// Calls the Claude Code CLI: `claude -p --output-format json --json-schema ... --system-prompt ... --tools ""`.
public struct ClaudeCLIProvider: TranslationProvider {
    public let id = "claude-cli"
    public let displayName = "Claude CLI"
    public var model: String?
    public var executableOverride: String?
    public var timeout: TimeInterval

    public init(model: String? = "sonnet", executableOverride: String? = nil, timeout: TimeInterval = 300) {
        self.model = model
        self.executableOverride = executableOverride
        self.timeout = timeout
    }

    public func executable() throws -> URL {
        guard let url = CLILocator.find("claude", override: executableOverride) else { throw TranslationError.cliNotFound("claude") }
        return url
    }

    public func healthCheck() async -> ProviderHealth {
        guard let exe = try? executable() else {
            return ProviderHealth(installed: false, message: "claude 실행 파일 없음")
        }
        guard let result = try? await CLIRunner.run(executable: exe, arguments: ["--version"], timeout: 15) else {
            return ProviderHealth(installed: true, executablePath: exe.path, message: "버전 확인 실패")
        }
        let version = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProviderHealth(installed: true, executablePath: exe.path, version: version.isEmpty ? nil : version)
    }

    public func completeJSON(instructions: String, input: String, schema: String) async throws -> Any {
        let exe = try executable()
        // No --bare: it skips keychain reads, so subscription (OAuth) auth fails. Instead trim the
        // context: own system prompt, no tools, empty working directory (no CLAUDE.md discovery).
        var args = ["-p", "--output-format", "json", "--json-schema", schema,
                    "--no-session-persistence", "--tools", "",
                    "--system-prompt", instructions]
        if let model, !model.isEmpty { args += ["--model", model] }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("paperlens-claude", isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        // Extended thinking is on by default in the CLI: one 10-paragraph batch spent ~28k thinking tokens
        // (300 s) for ~3k tokens of translation. Translation does not need it, so turn it off.
        let result = try await CLIRunner.run(executable: exe, arguments: args, stdin: input,
                                             environment: ["MAX_THINKING_TOKENS": "0"],
                                             workingDirectory: work, timeout: timeout)
        if result.timedOut { throw TranslationError.timeout(timeout) }

        let combined = result.stdout + "\n" + result.stderr
        if Self.looksLikeAuthProblem(combined) {
            throw TranslationError.authExpired(Self.firstLine(result.stderr.isEmpty ? result.stdout : result.stderr))
        }
        guard result.exitCode == 0 else {
            throw TranslationError.cliFailed(code: result.exitCode, detail: Self.firstLine(result.stderr.isEmpty ? result.stdout : result.stderr))
        }
        return try Self.parseObject(stdout: result.stdout)
    }

    static func parseObject(stdout: String) throws -> Any {
        guard let top = ProviderOutputParser.firstJSONObject(in: stdout) else {
            throw TranslationError.invalidOutput(firstLine(stdout))
        }
        guard let dict = top as? [String: Any] else { return top }
        if let isError = dict["is_error"] as? Bool, isError {
            let msg = (dict["result"] as? String) ?? "is_error"
            if looksLikeAuthProblem(msg) { throw TranslationError.authExpired(firstLine(msg)) }
            throw TranslationError.cliFailed(code: 1, detail: firstLine(msg))
        }
        if let structured = dict["structured_output"] as? [String: Any] { return structured }
        if dict["type"] as? String == "result" {
            if let text = dict["result"] as? String, let inner = ProviderOutputParser.firstJSONObject(in: text) { return inner }
            throw TranslationError.invalidOutput("structured_output 없음: " + firstLine(stdout))
        }
        return dict
    }

    static func looksLikeAuthProblem(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("not logged in") || lower.contains("please run /login") || lower.contains("invalid api key")
            || lower.contains("authentication_error") || (lower.contains("oauth token") && lower.contains("expired"))
            || lower.contains("please log in")
    }

    static func firstLine(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(t.prefix(300))
    }
}
