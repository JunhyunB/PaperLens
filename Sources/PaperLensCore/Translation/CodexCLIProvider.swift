import Foundation

/// Calls the OpenAI Codex CLI: `codex exec --output-schema ... -o <file> -`.
public struct CodexCLIProvider: TranslationProvider {
    public let id = "codex-cli"
    public let displayName = "Codex CLI"
    public var model: String?
    public var executableOverride: String?
    public var timeout: TimeInterval
    /// "low" | "medium" | "high" | ... | nil (CLI default)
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
            return ProviderHealth(installed: false, message: L("codex was not found"))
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

    public func completeJSON(instructions: String, input: String, schema: String) async throws -> Any {
        let exe = try executable()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("paperlens-codex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let schemaURL = work.appendingPathComponent("schema.json")
        try schema.write(to: schemaURL, atomically: true, encoding: .utf8)
        let outURL = work.appendingPathComponent("out.json")

        var args = ["exec", "--ephemeral", "--skip-git-repo-check", "-s", "read-only", "-C", work.path,
                    "--output-schema", schemaURL.path, "-o", outURL.path]
        if let model, !model.isEmpty { args += ["-m", model] }
        if let reasoningEffort, !reasoningEffort.isEmpty { args += ["-c", "model_reasoning_effort=\"\(reasoningEffort)\""] }
        args.append("-")

        let prompt = instructions + "\n\n" + input
        let result = try await CLIRunner.run(executable: exe, arguments: args, stdin: prompt, workingDirectory: work, timeout: timeout)
        let reason = Self.reason(stderr: result.stderr)
        if result.timedOut {
            // Without a connection Codex keeps trying and never ends by itself.
            if let reason, reason.lowercased().contains("reconnecting") { throw TranslationError.busy(reason) }
            throw TranslationError.timeout(timeout)
        }

        if let data = try? Data(contentsOf: outURL), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        if let obj = ProviderOutputParser.firstJSONObject(in: result.stdout) as? [String: Any] {
            return obj
        }
        guard result.exitCode == 0 else {
            throw CallTrouble.error(reason ?? CLIAccount.reason(stdout: result.stdout, stderr: result.stderr), exitCode: result.exitCode)
        }
        throw TranslationError.invalidOutput(String(result.stdout.suffix(300)))
    }

    /// Codex prints the whole prompt, paper text included, before its last "ERROR: ..." lines.
    static func reason(stderr: String) -> String? {
        stderr.split(whereSeparator: \.isNewline).last { $0.hasPrefix("ERROR:") }
            .map { String($0.dropFirst(6).trimmingCharacters(in: .whitespaces).prefix(300)) }
    }
}
