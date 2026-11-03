import Foundation

/// One selectable model for a provider.
public struct ModelOption: Identifiable, Hashable, Sendable {
    public var id: String
    public var displayName: String
    public var description: String?
    /// Reasoning effort levels the model accepts (Codex). Empty when not applicable.
    public var efforts: [String]
    public var defaultEffort: String?
    /// "codex" for native slugs, otherwise the slug prefix before "/" (e.g. "devin").
    public var group: String

    public init(id: String, displayName: String, description: String? = nil, efforts: [String] = [], defaultEffort: String? = nil, group: String = "codex") {
        self.id = id
        self.displayName = displayName
        self.description = description
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.group = group
    }
}

/// Where model lists come from. Codex caches its live catalog on disk; Claude Code has no list
/// command, so a built-in list plus free-form entry is used.
public enum ModelCatalog {
    public struct CodexCatalog: Sendable {
        public var models: [ModelOption]
        /// `model = "..."` in ~/.codex/config.toml
        public var defaultModel: String?
        /// `model_reasoning_effort = "..."` in ~/.codex/config.toml
        public var defaultEffort: String?
        public var fetchedAt: String?
        public var sourcePath: String
        public var error: String?
    }

    public static var codexHome: URL {
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty { return URL(fileURLWithPath: env) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    /// Reads the model catalog Codex uses: `model_catalog_json` from config.toml when set
    /// (kept current by the app that manages it), otherwise the cache Codex writes on its own runs.
    public static func codex() -> CodexCatalog {
        let config = codexConfig()
        var sourceURL = codexHome.appendingPathComponent("models_cache.json")
        if let custom = config["model_catalog_json"], !custom.isEmpty {
            let url = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
            if FileManager.default.fileExists(atPath: url.path) { sourceURL = url }
        }
        var catalog = CodexCatalog(models: [], sourcePath: sourceURL.path)
        catalog.defaultModel = config["model"]
        catalog.defaultEffort = config["model_reasoning_effort"]

        guard let data = try? Data(contentsOf: sourceURL) else {
            catalog.error = "모델 목록 파일이 없습니다. codex를 한 번 실행하면 models_cache.json이 생성됩니다."
            return catalog
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path), let date = attrs[.modificationDate] as? Date {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH:mm"
            catalog.fetchedAt = f.string(from: date)
        }
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = top["models"] as? [[String: Any]] else {
            catalog.error = "models_cache.json 형식을 읽을 수 없음"
            return catalog
        }
        if catalog.fetchedAt == nil, let f = top["fetched_at"] { catalog.fetchedAt = "\(f)" }

        var options: [(String, Int, String, ModelOption)] = []
        for item in list {
            guard let slug = item["slug"] as? String, !slug.isEmpty else { continue }
            let visibility = (item["visibility"] as? String) ?? "list"
            if visibility == "hide" { continue }
            let efforts = ((item["supported_reasoning_levels"] as? [[String: Any]]) ?? []).compactMap { $0["effort"] as? String }
            let group = slug.contains("/") ? String(slug.split(separator: "/")[0]) : "codex"
            let option = ModelOption(id: slug,
                                     displayName: (item["display_name"] as? String) ?? slug,
                                     description: item["description"] as? String,
                                     efforts: efforts,
                                     defaultEffort: item["default_reasoning_level"] as? String,
                                     group: group)
            options.append((group == "codex" ? "" : group, (item["priority"] as? Int) ?? Int.max, slug, option))
        }
        catalog.models = options.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }.map(\.3)
        return catalog
    }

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

    /// Claude Code accepts family aliases (always the newest of that family) or full model ids.
    /// Kept as a built-in list because the CLI has no model-list command; the settings UI also
    /// accepts any id typed by hand.
    public static let claudeAliases: [ModelOption] = [
        ModelOption(id: "sonnet", displayName: "sonnet", description: "최신 Sonnet (속도·품질 균형, 번역 기본값)"),
        ModelOption(id: "haiku", displayName: "haiku", description: "최신 Haiku (가장 빠르고 가벼움)"),
        ModelOption(id: "opus", displayName: "opus", description: "최신 Opus (가장 꼼꼼함, 느림)"),
        ModelOption(id: "fable", displayName: "fable", description: "최신 Fable (최상위 모델, 가장 느리고 사용량 소모 큼)"),
    ]

    public static let claudeKnownIDs: [ModelOption] = [
        ModelOption(id: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5"),
        ModelOption(id: "claude-haiku-5-5", displayName: "Claude Haiku 5.5"),
        ModelOption(id: "claude-opus-5-5", displayName: "Claude Opus 5.5"),
        ModelOption(id: "claude-fable-5-1", displayName: "Claude Fable 5.1"),
        ModelOption(id: "claude-sonnet-5", displayName: "Claude Sonnet 5"),
        ModelOption(id: "claude-opus-5", displayName: "Claude Opus 5"),
        ModelOption(id: "claude-opus-4-8", displayName: "Claude Opus 4.8"),
        ModelOption(id: "claude-sonnet-4-6", displayName: "Claude Sonnet 4.6"),
        ModelOption(id: "claude-haiku-4-5", displayName: "Claude Haiku 4.5"),
    ]

    public static func claude() -> [ModelOption] { claudeAliases + claudeKnownIDs }
}
