import Foundation
import PaperLensCore

/// Persisted user settings (one JSON blob in UserDefaults).
struct AppSettings: Codable, Equatable {
    var providerID = "claude-cli"
    var claudeModel = "sonnet"
    var codexModel = ""
    var codexEffort = "low"
    var concurrency = 2
    var timeoutSeconds = 300
    var claudePath = ""
    var codexPath = ""
    var vaultPath = AppSettings.defaultVaultPath()
    var autoTranslate = true
    var autoExport = true
    var downloadPDF = true
    var restorePDFMath = true
    /// PDF files are imported in layout-preserving mode (translated PDF with the original look).
    var pdfLayoutMode = true
    var fontSize = 17
    var theme = "auto"
    /// Letters of the reader page: "serif" or "sans".
    var readerFont = "serif"
    /// Folders inside the vault (relative paths). Empty template = built-in note template.
    var inboxFolder = "10_INBOX"
    var papersFolder = "15_Papers"
    var translationsFolder = "11_Translations"
    var templatePath = "00_System/template/inbox 논문 템플릿.md"
    /// Question panel: the agent picked last, and a model and effort per agent (empty = that CLI's default).
    var askAgent = "claude"
    var askClaudeModel = ""
    var askCodexModel = ""
    var askAntigravityModel = ""
    var askClaudeEffort = ""
    var askCodexEffort = "low"
    /// False until the first-run setup sheet is finished (or skipped).
    var setupDone = false

    static let defaultsKey = "paperlens.settings"

    /// PAPERLENS_DEFAULTS_SUITE: keep settings in a separate UserDefaults domain (tests), not the real one.
    static var defaults: UserDefaults {
        if let suite = ProcessInfo.processInfo.environment["PAPERLENS_DEFAULTS_SUITE"], !suite.isEmpty,
           let d = UserDefaults(suiteName: suite) { return d }
        return .standard
    }

    /// Vaults Obsidian knows about (its own vault list), most recently opened first.
    static func knownObsidianVaults() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let url = home.appendingPathComponent("Library/Application Support/obsidian/obsidian.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vaults = json["vaults"] as? [String: [String: Any]] else { return [] }
        return vaults.values
            .compactMap { v -> (String, Double)? in
                guard let path = v["path"] as? String, FileManager.default.fileExists(atPath: path) else { return nil }
                return (path, (v["ts"] as? Double) ?? 0)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    static func defaultVaultPath() -> String { knownObsidianVaults().first ?? "" }

    /// Stored values are laid over the defaults, so settings saved by an older version (missing newer
    /// keys) still load instead of falling back to all defaults.
    static func load() -> AppSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any]
        else { return AppSettings() }
        var merged = base.merging(stored) { _, new in new }
        // Settings from before the setup sheet existed: that user is already set up.
        if stored["setupDone"] == nil { merged["setupDone"] = true }
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged),
              let s = try? JSONDecoder().decode(AppSettings.self, from: mergedData) else { return AppSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { Self.defaults.set(data, forKey: Self.defaultsKey) }
    }

    /// Path typed in the settings for an account's tool; nil = find it.
    func cliPath(_ account: CLIAccount) -> String? {
        let path = account == .claude ? claudePath : account == .gpt ? codexPath : ""
        return path.isEmpty ? nil : path
    }

    /// The chosen effort, unless the chosen model does not have that level.
    func codexEffort(models list: ModelList?) -> String? {
        if let list { return list.effort(codexEffort, model: codexModel) }
        return codexEffort.isEmpty ? nil : codexEffort
    }

    func makeProvider(models: [CLIAccount: ModelList]) -> any TranslationProvider {
        let timeout = TimeInterval(max(30, timeoutSeconds))
        switch providerID {
        case "codex-cli":
            return CodexCLIProvider(model: codexModel.isEmpty ? nil : codexModel,
                                    executableOverride: cliPath(.gpt),
                                    timeout: timeout,
                                    reasoningEffort: codexEffort(models: models[.gpt]))
        default:
            return ClaudeCLIProvider(model: claudeModel.isEmpty ? nil : claudeModel,
                                     executableOverride: cliPath(.claude),
                                     timeout: timeout)
        }
    }

    var vaultConfig: VaultConfig? {
        guard !vaultPath.isEmpty else { return nil }
        var c = VaultConfig(vaultRoot: URL(fileURLWithPath: (vaultPath as NSString).expandingTildeInPath))
        func clean(_ s: String, _ fallback: String) -> String {
            let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.whitespaces))
            return t.isEmpty ? fallback : t
        }
        c.inboxDirectory = clean(inboxFolder, c.inboxDirectory)
        c.papersDirectory = clean(papersFolder, c.papersDirectory)
        c.translationsDirectory = clean(translationsFolder, c.translationsDirectory)
        c.templatePath = templatePath.trimmingCharacters(in: .whitespaces)
        return c
    }
}
