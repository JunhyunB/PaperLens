import Foundation
import PaperLensCore

/// Persisted user settings (one JSON blob in UserDefaults).
struct AppSettings: Codable, Equatable {
    /// The app's own words (`UILanguage`), and what papers are translated into from now on (`TargetLanguage`).
    var uiLanguage = UILanguage.en.rawValue
    var targetLanguage = TargetLanguage.preferred().rawValue
    var providerID = "claude-cli"
    var claudeModel = "sonnet"
    /// "off" (shown as "Default": no level is sent) or one of the model's levels.
    var claudeEffort = ClaudeCLIProvider.noEffort
    var codexModel = ""
    var codexEffort = "low"
    var concurrency = 2
    var timeoutSeconds = 300
    var claudePath = ""
    var codexPath = ""
    /// Where paper files go when they are saved outside the app: "folder", "obsidian" or "app" (nowhere).
    var keepFiles = "folder"
    var filesFolder = "~/Documents/PaperLens"
    var vaultPath = AppSettings.defaultVaultPath()
    var autoTranslate = true
    /// Saves the files as soon as a translation finishes.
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
    /// Summary videos: who writes them ("" = the agent of the questions), and a model and effort per agent, apart from the questions.
    var filmAgent = ""
    var filmClaudeModel = ""
    var filmCodexModel = ""
    var filmClaudeEffort = ""
    var filmCodexEffort = ""
    /// Who reads them (`NarrationVoice.id`).
    var filmVoice = NarrationVoice.standard.id
    /// New versions are fetched without asking and put in place when the app quits (`UpdateChecker`).
    var autoUpdate = false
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
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any]
        else { return AppSettings() }
        let merged = base.merging(SettingsUpgrade.fill(saved)) { _, new in new }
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

    /// The effort to send with a translation to Claude, for a model that has it; otherwise none.
    func claudeEffort(models list: ModelList?) -> String {
        guard claudeEffort != ClaudeCLIProvider.noEffort else { return claudeEffort }
        return list?.effort(claudeEffort, model: claudeModel) ?? (list == nil ? claudeEffort : ClaudeCLIProvider.noEffort)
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
                                     timeout: timeout,
                                     effort: claudeEffort(models: models[.claude]))
        }
    }

    /// The app's words, and those macOS puts into it: the standard menus and the file chooser follow `AppleLanguages`,
    /// which is read at launch, so they change with the next one.
    func applyLanguage() {
        let ui = UILanguage(rawValue: uiLanguage) ?? .en
        UILanguage.current = ui
        guard Self.defaults === UserDefaults.standard, let app = Bundle.main.bundleIdentifier else { return }
        let system = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String] ?? []
        let wanted = [ui.rawValue] + system.filter { Locale.Language(identifier: $0).languageCode?.identifier != ui.rawValue }
        if UserDefaults.standard.persistentDomain(forName: app)?["AppleLanguages"] as? [String] != wanted { UserDefaults.standard.set(wanted, forKey: "AppleLanguages") }
    }

    var language: TargetLanguage { TargetLanguage(rawValue: targetLanguage) ?? .ko }

    /// The folder with the plain copies, when that is where paper files go.
    var plainFolder: URL? {
        let path = filesFolder.trimmingCharacters(in: .whitespaces)
        guard keepFiles == "folder", !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    var vaultConfig: VaultConfig? {
        guard keepFiles == "obsidian", !vaultPath.isEmpty else { return nil }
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
