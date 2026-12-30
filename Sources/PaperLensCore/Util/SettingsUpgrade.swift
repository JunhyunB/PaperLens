import Foundation

/// Settings stored by an older version, with the choices it did not have yet filled in the way that version
/// worked: Korean screens, translations into Korean, paper files in the vault that was set (or nowhere).
public enum SettingsUpgrade {
    public static func fill(_ stored: [String: Any]) -> [String: Any] {
        var s = stored
        // From before the first-run screen existed: that person is set up.
        if s["setupDone"] == nil { s["setupDone"] = true }
        // Installed but never set up: starts like everybody else.
        guard s["setupDone"] as? Bool == true else { return s }
        if s["uiLanguage"] == nil { s["uiLanguage"] = UILanguage.ko.rawValue }
        if s["targetLanguage"] == nil { s["targetLanguage"] = TargetLanguage.ko.rawValue }
        if s["keepFiles"] == nil { s["keepFiles"] = (s["vaultPath"] as? String)?.isEmpty == true ? "app" : "obsidian" }
        return s
    }
}
