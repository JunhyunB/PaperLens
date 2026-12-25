import Foundation

/// One model a tool offers.
public struct ModelOption: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var displayName: String
    public var description: String?
    /// For a name that moves on with new releases ("opus"): the model it means right now ("Opus 5.5").
    public var current: String?
    /// Reasoning effort levels the model accepts. Empty when the tool does not say.
    public var efforts: [String]
    public var defaultEffort: String?
    /// The provider in front of a "/" in the name (Codex with other providers), otherwise nil.
    public var group: String?

    public init(id: String, displayName: String? = nil, description: String? = nil, current: String? = nil,
                efforts: [String] = [], defaultEffort: String? = nil, group: String? = nil) {
        self.id = id
        self.displayName = displayName ?? id
        self.description = description.flatMap { $0.isEmpty ? nil : $0 }
        self.current = current
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.group = group
    }
}

/// What one installed tool offers, in its own words.
public struct ModelList: Codable, Equatable, Sendable {
    public var models: [ModelOption]
    /// What the tool uses when no model is named.
    public var defaultModel: String?
    public var defaultEffort: String?
    public var toolVersion: String?
    public var readAt = Date()

    public init(models: [ModelOption], defaultModel: String? = nil, defaultEffort: String? = nil, toolVersion: String? = nil) {
        self.models = models; self.defaultModel = defaultModel; self.defaultEffort = defaultEffort; self.toolVersion = toolVersion
    }

    /// An empty name means the tool's default model.
    public func option(_ model: String) -> ModelOption? {
        let id = model.isEmpty ? defaultModel : model
        return models.first { $0.id == id }
    }

    /// The effort to send: the wanted one, or the model's own default (nil = say nothing) when it does not know that level.
    public func effort(_ wanted: String, model: String) -> String? {
        guard !wanted.isEmpty else { return nil }
        guard let o = option(model), !o.efforts.isEmpty, !o.efforts.contains(wanted) else { return wanted }
        return o.defaultEffort
    }
}

public enum ModelListError: LocalizedError, Equatable {
    case notInstalled(CLIAccount)
    case signIn(CLIAccount)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let a): return "\(a.command) 명령을 찾지 못했습니다."
        case .signIn(let a): return "\(a.displayName) 로그인이 필요합니다."
        case .failed(let m): return m.isEmpty ? "알 수 없는 답을 받았습니다." : m
        }
    }
}

/// Asks the installed tools which models they offer. No model name is written down here: when a tool is
/// updated, its answer changes and the app follows. None of the questions uses up any quota.
public enum ModelCatalog {
    public static func read(_ account: CLIAccount, override: String? = nil) async throws -> ModelList {
        guard let exe = account.executable(override: override) else { throw ModelListError.notInstalled(account) }
        async let version = toolVersion(exe)
        let call = question(account)
        let result: CLIResult
        do {
            result = try await CLIRunner.run(executable: exe, arguments: call.arguments, stdin: call.stdin,
                                             workingDirectory: FileManager.default.temporaryDirectory, timeout: 30)
        } catch {
            throw ModelListError.failed(error.localizedDescription)
        }
        var list = parse(account, stdout: result.stdout)
        if account == .gpt {
            // `debug models` may go away one day; Codex also keeps its list in a file.
            if list == nil { list = codexFile().flatMap { try? Data(contentsOf: $0) }.flatMap(parseCodex) }
            let config = codexConfig()
            list?.defaultModel = config["model"]
            list?.defaultEffort = config["model_reasoning_effort"]
        }
        guard var list else {
            if result.timedOut { throw ModelListError.failed("30초 안에 답이 없었습니다.") }
            if CLIAccount.looksSignedOut(result.stderr + result.stdout) { throw ModelListError.signIn(account) }
            throw ModelListError.failed(CLIAccount.reason(stdout: result.stdout, stderr: result.stderr))
        }
        list.toolVersion = await version
        return list
    }

    /// Changes when the tool is updated or another one is used, without running it.
    public static func toolStamp(_ account: CLIAccount, override: String? = nil) -> String? {
        guard let file = account.executable(override: override)?.resolvingSymlinksInPath(),
              let a = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
        let date = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(file.path) \(a[.systemFileNumber] ?? 0) \(a[.size] ?? 0) \(date)"
    }

    static func question(_ account: CLIAccount) -> (arguments: [String], stdin: String?) {
        switch account {
        case .claude:
            // The greeting the Agent SDK starts with. Its answer lists the models; no message is sent to one.
            // Without the user's hooks, MCP servers and session files, like the questions in `AskAgent`.
            return (["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                     "--setting-sources", "project", "--strict-mcp-config", "--tools", "", "--no-session-persistence"],
                    #"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n")
        case .gpt: return (["debug", "models"], nil)
        case .gemini: return (["models"], nil)
        }
    }

    static func parse(_ account: CLIAccount, stdout: String) -> ModelList? {
        switch account {
        case .claude: return parseClaude(stdout)
        case .gpt: return parseCodex(Data(stdout.utf8))
        case .gemini: return parseAntigravity(stdout)
        }
    }

    // MARK: - Claude

    static func parseClaude(_ stdout: String) -> ModelList? {
        for line in stdout.split(whereSeparator: \.isNewline) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let answer = (o["response"] as? [String: Any])?["response"] as? [String: Any],
                  let items = answer["models"] as? [[String: Any]] else { continue }
            var moving: [ModelOption] = [], fixed: [ModelOption] = []
            var defaultModel: String?
            for item in items {
                guard let id = item["value"] as? String, !id.isEmpty else { continue }
                let full = item["resolvedModel"] as? String ?? id
                let shown = item["displayName"] as? String ?? id
                let name = id == "default" || !shown.contains(where: \.isNumber) ? readableName(full) : shown
                if id == "default" { defaultModel = name; continue }
                let efforts = item["supportedEffortLevels"] as? [String] ?? []
                let about = item["description"] as? String
                if full != id { moving.append(ModelOption(id: id, description: about, current: name, efforts: efforts)) }
                // Also by its full name, for staying on this version when the short name moves on.
                if !fixed.contains(where: { $0.id == full }) {
                    fixed.append(ModelOption(id: full, displayName: name, description: about, efforts: efforts))
                }
            }
            return fixed.isEmpty ? nil : ModelList(models: moving + fixed, defaultModel: defaultModel)
        }
        return nil
    }

    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5". Anything else stays as it is.
    static func readableName(_ id: String) -> String {
        guard let m = id.wholeMatch(of: #/claude-([a-z]+)-(\d{1,2}(?:-\d{1,2})*)(?:-\d{8})?(\[.+\])?/#) else { return id }
        return m.1.prefix(1).uppercased() + m.1.dropFirst() + " " + m.2.replacing("-", with: ".") + (m.3.map { " \($0)" } ?? "")
    }

    // MARK: - Codex

    static func parseCodex(_ data: Data) -> ModelList? {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = top["models"] as? [[String: Any]] else { return nil }
        let found = items.compactMap { item -> (String, Int, String, ModelOption)? in
            guard let slug = item["slug"] as? String, !slug.isEmpty, item["visibility"] as? String != "hide" else { return nil }
            let group = slug.contains("/") ? String(slug.prefix { $0 != "/" }) : nil
            let efforts = (item["supported_reasoning_levels"] as? [[String: Any]] ?? []).compactMap { $0["effort"] as? String }
            return (group ?? "", item["priority"] as? Int ?? .max, slug,
                    ModelOption(id: slug, displayName: item["display_name"] as? String, description: item["description"] as? String,
                                efforts: efforts, defaultEffort: item["default_reasoning_level"] as? String, group: group))
        }
        guard !found.isEmpty else { return nil }
        return ModelList(models: found.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }.map(\.3))
    }

    static var codexHome: URL {
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty { return URL(fileURLWithPath: env) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    /// `model_catalog_json` from config.toml when set, otherwise the list Codex saves on its own runs.
    static func codexFile() -> URL? {
        let custom = codexConfig()["model_catalog_json"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        return [custom, codexHome.appendingPathComponent("models_cache.json")].compactMap { $0 }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The model Codex runs with outside the app (config.toml).
    public static func codexDefaultModel() -> String? { codexConfig()["model"] }

    /// Top-level `key = "value"` pairs from ~/.codex/config.toml (string values only).
    static func codexConfig() -> [String: String] {
        guard let text = try? String(contentsOf: codexHome.appendingPathComponent("config.toml"), encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        var inTable = false
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inTable = true; continue }
            if inTable || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let hash = value.firstIndex(of: "#"), !value.hasPrefix("\"") { value = String(value[..<hash]).trimmingCharacters(in: .whitespaces) }
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                out[key] = String(value.dropFirst().dropLast())
            } else {
                out[key] = value
            }
        }
        return out
    }

    // MARK: - Antigravity

    /// `<id><tab><name>` per line; a line that is only an id counts too, other lines are messages.
    static func parseAntigravity(_ stdout: String) -> ModelList? {
        let models = stdout.split(whereSeparator: \.isNewline).compactMap { line -> ModelOption? in
            let parts = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let id = parts.first, id.wholeMatch(of: #/[A-Za-z0-9][\w./:\-]*/#) != nil,
                  parts.count > 1 || id.contains("-") else { return nil }
            return ModelOption(id: id, displayName: parts.count > 1 ? parts[1] : nil)
        }
        return models.isEmpty ? nil : ModelList(models: models)
    }

    private static func toolVersion(_ exe: URL) async -> String? {
        guard let r = try? await CLIRunner.run(executable: exe, arguments: ["--version"], workingDirectory: FileManager.default.temporaryDirectory, timeout: 15),
              let m = r.stdout.firstMatch(of: #/\d+(?:\.\d+)+[\w.\-]*/#) else { return nil }
        return String(m.0)
    }
}
