import AppKit
import PaperLensCore

/// Looks at the latest GitHub release and offers the new DMG when it is newer than this app.
/// The repository is private, so the request carries the GitHub CLI's token when `gh` is installed
/// and logged in; without it the check quietly finds nothing.
@MainActor
enum UpdateChecker {
    static let repository = "ddoch11/PaperLens"
    static let downloadURL = URL(string: "https://github.com/\(repository)/releases/latest/download/PaperLens.dmg")!
    private static let skippedKey = "paperlens.skippedVersion"
    private static let lastCheckKey = "paperlens.lastUpdateCheck"

    struct Release { var version: String; var notes: String; var page: URL? }

    /// Version of the running app ("2.0.0"); nil when run as a bare executable.
    static var currentVersion: String? {
        if let forced = ProcessInfo.processInfo.environment["PAPERLENS_VERSION"], !forced.isEmpty { return forced }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// "v2.1.0" > "2.0.9": compares the numeric parts.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) } }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// At launch: at most once every 12 hours, and silent unless there is something new.
    static func checkAtLaunch() {
        guard currentVersion != nil else { return }
        let defaults = UserDefaults.standard
        let forced = ProcessInfo.processInfo.environment["PAPERLENS_VERSION"] != nil
        if !forced, let last = defaults.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < 12 * 3600 { return }
        defaults.set(Date(), forKey: lastCheckKey)
        check(userInitiated: false)
    }

    static func check(userInitiated: Bool) {
        guard let current = currentVersion else {
            if userInitiated { inform("버전 정보를 알 수 없습니다", "앱 묶음으로 실행했을 때만 업데이트를 확인합니다.") }
            return
        }
        Task {
            let release = await latestRelease()
            guard let release else {
                NSLog("PaperLens update check: no release info (current %@)", current)
                if userInitiated {
                    inform("업데이트를 확인하지 못했습니다", "비공개 저장소라 GitHub CLI(gh) 로그인이 필요합니다. 터미널에서 `gh auth login` 을 한 번 실행한 뒤 다시 시도하세요.")
                }
                return
            }
            let newer = isNewer(release.version, than: current)
            NSLog("PaperLens update check: current %@, latest %@, newer %@", current, release.version, newer ? "yes" : "no")
            guard newer else {
                if userInitiated { inform("최신 버전입니다", "PaperLens \(current)") }
                return
            }
            if !userInitiated, UserDefaults.standard.string(forKey: skippedKey) == release.version { return }
            if ProcessInfo.processInfo.environment["PAPERLENS_UPDATE_DRYRUN"] == "1" { return }
            offer(release, current: current)
        }
    }

    private static func offer(_ release: Release, current: String) {
        let alert = NSAlert()
        alert.messageText = "PaperLens \(release.version) 이 나왔습니다"
        let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        alert.informativeText = "지금 버전은 \(current) 입니다." + (notes.isEmpty ? "" : "\n\n" + String(notes.prefix(600)))
            + "\n\n내려받은 DMG를 열고 PaperLens를 Applications로 끌어 넣어 덮어쓰면 됩니다. 라이브러리와 번역은 그대로 남습니다."
        alert.addButton(withTitle: "내려받기")
        alert.addButton(withTitle: "나중에")
        alert.addButton(withTitle: "이 버전 건너뛰기")
        switch alert.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(downloadURL)
        case .alertThirdButtonReturn: UserDefaults.standard.set(release.version, forKey: skippedKey)
        default: break
        }
    }

    private static func inform(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private static func latestRelease() async -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let token = await githubToken() { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, notes: object["body"] as? String ?? "", page: (object["html_url"] as? String).flatMap(URL.init(string:)))
    }

    /// The GitHub CLI's token, if `gh` is installed and logged in.
    private static func githubToken() async -> String? {
        guard let gh = CLILocator.find("gh", override: nil),
              let result = try? await CLIRunner.run(executable: gh, arguments: ["auth", "token"], timeout: 10), result.exitCode == 0 else { return nil }
        let token = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }
}
