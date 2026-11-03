import Foundation

/// Translates through the OpenAI Codex CLI: `codex exec --output-schema ... -o <file> -`.
public struct CodexCLIProvider: TranslationProvider {
    public let id = "codex-cli"
    public let displayName = "Codex CLI"
    public var model: String?
    public var executableOverride: String?
    public var timeout: TimeInterval
    /// "low" | "medium" | "high" | nil (CLI default)
    public var reasoningEffort: String?

    public init(model: String? = nil, executableOverride: String? = nil, timeout: TimeInterval = 300, reasoningEffort: String? = "low") {
        self.model = model
        self.executableOverride = executableOverride
        self.timeout = timeout
        self.reasoningEffort = reasoningEffort
    }

    public func executable() throws -> URL {
        guard let url = CLILocator.find("codex", override: executableOverride) else { throw TranslationError.cliNotFound("codex") }
        return url
    }

    public func healthCheck() async -> ProviderHealth {
        guard let exe = try? executable() else {
            return ProviderHealth(installed: false, message: "codex 실행 파일 없음")
        }
        var health = ProviderHealth(installed: true, executablePath: exe.path)
        if let v = try? await CLIRunner.run(executable: exe, arguments: ["--version"], timeout: 15) {
            let version = v.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            health.version = version.isEmpty ? nil : version
        }
        if let login = try? await CLIRunner.run(executable: exe, arguments: ["login", "status"], timeout: 15) {
            let text = (login.stdout + login.stderr).lowercased()
            if text.contains("not logged in") { health.authenticated = false }
            else if text.contains("logged in") { health.authenticated = true }
            health.message = (login.stdout + login.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return health
    }

    public func translate(_ request: TranslationRequest) async throws -> [ParagraphOutput] {
        let exe = try executable()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("paperlens-codex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let schemaURL = work.appendingPathComponent("schema.json")
        try TranslationPrompt.outputSchemaJSON.write(to: schemaURL, atomically: true, encoding: .utf8)
        let outURL = work.appendingPathComponent("out.json")

        var args = ["exec", "--ephemeral", "--skip-git-repo-check", "-s", "read-only", "-C", work.path,
                    "--output-schema", schemaURL.path, "-o", outURL.path]
        if let model, !model.isEmpty { args += ["-m", model] }
        if let reasoningEffort, !reasoningEffort.isEmpty { args += ["-c", "model_reasoning_effort=\"\(reasoningEffort)\""] }
        args.append("-")

        let prompt = TranslationPrompt.build(request)
        let result = try await CLIRunner.run(executable: exe, arguments: args, stdin: prompt, workingDirectory: work, timeout: timeout)
        if result.timedOut { throw TranslationError.timeout(timeout) }

        let combined = result.stdout + "\n" + result.stderr
        if Self.looksLikeAuthProblem(combined) {
            throw TranslationError.authExpired(String(combined.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
        }

        if let data = try? Data(contentsOf: outURL), let obj = try? JSONSerialization.jsonObject(with: data),
           let out = ProviderOutputParser.paragraphs(fromJSONObject: obj) {
            return out
        }
        if let obj = ProviderOutputParser.firstJSONObject(in: result.stdout), let out = ProviderOutputParser.paragraphs(fromJSONObject: obj) {
            return out
        }
        guard result.exitCode == 0 else {
            throw TranslationError.cliFailed(code: result.exitCode, detail: String((result.stderr.isEmpty ? result.stdout : result.stderr).suffix(300)))
        }
        throw TranslationError.invalidOutput(String(result.stdout.suffix(300)))
    }

    static func looksLikeAuthProblem(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("not logged in") || lower.contains("codex login") || lower.contains("401 unauthorized")
            || lower.contains("authentication") && lower.contains("fail")
    }
}
