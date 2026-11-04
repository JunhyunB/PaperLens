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

    static let defaultsKey = "paperlens.settings"

    static func defaultVaultPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidate = "\(home)/Library/Mobile Documents/com~apple~CloudDocs/obsidian"
        return FileManager.default.fileExists(atPath: candidate) ? candidate : ""
    }

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }

    func makeProvider() -> any TranslationProvider {
        let timeout = TimeInterval(max(30, timeoutSeconds))
        switch providerID {
        case "codex-cli":
            return CodexCLIProvider(model: codexModel.isEmpty ? nil : codexModel,
                                    executableOverride: codexPath.isEmpty ? nil : codexPath,
                                    timeout: timeout,
                                    reasoningEffort: codexEffort.isEmpty ? nil : codexEffort)
        default:
            return ClaudeCLIProvider(model: claudeModel.isEmpty ? nil : claudeModel,
                                     executableOverride: claudePath.isEmpty ? nil : claudePath,
                                     timeout: timeout)
        }
    }

    var vaultConfig: VaultConfig? {
        guard !vaultPath.isEmpty else { return nil }
        return VaultConfig(vaultRoot: URL(fileURLWithPath: (vaultPath as NSString).expandingTildeInPath))
    }
}
