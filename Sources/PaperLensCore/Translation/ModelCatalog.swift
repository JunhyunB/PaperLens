import Foundation

/// One selectable model for a provider.
public struct ModelOption: Identifiable, Hashable, Sendable {
    public var id: String
    public var displayName: String
    public var description: String?
    /// Reasoning effort levels the model accepts (Codex). Empty when not applicable.
    public var efforts: [String]
    public var defaultEffort: String?

    public init(id: String, displayName: String, description: String? = nil, efforts: [String] = [], defaultEffort: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.description = description
        self.efforts = efforts
        self.defaultEffort = defaultEffort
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

    /// Reads the catalog Codex itself cached on its last run (refreshed whenever codex runs).
    public static func codex() -> CodexCatalog {
        let cacheURL = codexHome.appendingPathComponent("models_cache.json")
        var catalog = CodexCatalog(models: [], sourcePath: cacheURL.path)
        (catalog.defaultModel, catalog.defaultEffort) = codexConfigDefaults()

        guard let data = try? Data(contentsOf: cacheURL) else {
            catalog.error = "models_cache.json 없음. codex를 한 번 실행하면 생성됩니다."
            return catalog
        }
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = top["models"] as? [[String: Any]] else {
            catalog.error = "models_cache.json 형식을 읽을 수 없음"
            return catalog
        }
        if let f = top["fetched_at"] { catalog.fetchedAt = "\(f)" }

        var options: [(Int, ModelOption)] = []
        for item in list {
            guard let slug = item["slug"] as? String, !slug.isEmpty else { continue }
            let visibility = (item["visibility"] as? String) ?? "list"
            if visibility == "hide" { continue }
            let efforts = ((item["supported_reasoning_levels"] as? [[String: Any]]) ?? []).compactMap { $0["effort"] as? String }
            let option = ModelOption(id: slug,
                                     displayName: (item["display_name"] as? String) ?? slug,
                                     description: item["description"] as? String,
                                     efforts: efforts,
                                     defaultEffort: item["default_reasoning_level"] as? String)
            options.append(((item["priority"] as? Int) ?? Int.max, option))
        }
        catalog.models = options.sorted { $0.0 < $1.0 }.map(\.1)
        return catalog
    }

    static func codexConfigDefaults() -> (String?, String?) {
        guard let text = try? String(contentsOf: codexHome.appendingPathComponent("config.toml"), encoding: .utf8) else { return (nil, nil) }
        func value(_ key: String) -> String? {
            let pattern = "(?m)^\\s*\(key)\\s*=\\s*\"([^\"]+)\""
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
        return (value("model"), value("model_reasoning_effort"))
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
