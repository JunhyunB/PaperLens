import AppKit
import CryptoKit

/// The Dock keeps its own picture of an app that is pinned there and goes on showing it after an update brought a new icon,
/// whether the app runs or not. It looks again only when it starts. So: once after an icon change, the Dock is started again.
@MainActor
enum DockIcon {
    /// The icon the Dock was last made to look at.
    private static let seenKey = "paperlens.dockIcon"

    /// At launch. Does nothing for a new user, for the same icon as last time, or when the app is not pinned.
    static func refreshIfChanged() {
        let app = Bundle.main.bundleURL, defaults = AppSettings.defaults
        guard app.pathExtension == "app", let icon = digest(of: app), defaults.string(forKey: seenKey) != icon else { return }
        // Up to 0.0.9 nothing was noted: someone who has used the app before may have the old picture.
        let mayBeOld = defaults.string(forKey: seenKey) != nil || AppStore.shared.settings.setupDone
        defaults.set(icon, forKey: seenKey)
        guard mayBeOld, isPinned(app) else { return }
        NSLog("PaperLens: new icon, starting the Dock again")
        restartDock(app)
    }

    private static func digest(of app: URL) -> String? {
        let resources = app.appendingPathComponent("Contents/Resources")
        let files = ["Assets.car", "PaperLens.icns"].compactMap { try? Data(contentsOf: resources.appendingPathComponent($0)) }
        guard !files.isEmpty else { return nil }
        return SHA256.hash(data: files.reduce(Data(), +)).map { String(format: "%02x", $0) }.joined()
    }

    private static func isPinned(_ app: URL) -> Bool {
        let tiles = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]] ?? []
        return tiles.contains { tile in
            let file = (tile["tile-data"] as? [String: Any])?["file-data"] as? [String: Any]
            guard let url = (file?["_CFURLString"] as? String).flatMap(URL.init(string:)), url.isFileURL else { return false }
            return url.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path
        }
    }

    /// The pictures the Dock has stored go too: once, starting it again was not enough. It makes them anew.
    private static func restartDock(_ app: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: app.path)
        var folder = [CChar](repeating: 0, count: Int(PATH_MAX))
        if confstr(_CS_DARWIN_USER_CACHE_DIR, &folder, folder.count) > 0 {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: String(cString: folder)).appendingPathComponent("com.apple.dock.iconcache"))
        }
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").forEach { kill($0.processIdentifier, SIGTERM) }
    }
}
