import AppKit
import PaperLensCore

/// Looks at the latest GitHub release and, when it is newer than this app, updates in place:
/// downloads the DMG, checks the app inside, swaps it for the running bundle and reopens.
/// The repository is private, so the request carries the GitHub CLI's token when `gh` is installed
/// and logged in; without it the check quietly finds nothing.
@MainActor
enum UpdateChecker {
    static let repository = "ddoch11/PaperLens"
    static let downloadURL = URL(string: "https://github.com/\(repository)/releases/latest/download/PaperLens.dmg")!
    private static let skippedKey = "paperlens.skippedVersion"
    private static let lastCheckKey = "paperlens.lastUpdateCheck"

    struct Release { var version: String; var notes: String; var page: URL?; var asset: URL?; var token: String? }

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }

    /// Version of the running app ("2.0.0"); nil when run as a bare executable.
    static var currentVersion: String? {
        if let forced = ProcessInfo.processInfo.environment["PAPERLENS_VERSION"], !forced.isEmpty { return forced }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// "2.0.2 (빌드 3)" for the menu and the settings window.
    static var versionLabel: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return (currentVersion ?? "개발 빌드") + (build.map { " (빌드 \($0))" } ?? "")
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
                if userInitiated { inform("최신 버전입니다", "설치된 버전: PaperLens \(versionLabel)\nGitHub 최신 버전: \(release.version)") }
                return
            }
            if !userInitiated, UserDefaults.standard.string(forKey: skippedKey) == release.version { return }
            if ProcessInfo.processInfo.environment["PAPERLENS_UPDATE_DRYRUN"] == "1" { return }
            // PAPERLENS_UPDATE_AUTO=1: install without asking (tests).
            if ProcessInfo.processInfo.environment["PAPERLENS_UPDATE_AUTO"] == "1" { install(release); return }
            offer(release, current: current)
        }
    }

    private static func offer(_ release: Release, current: String) {
        let alert = NSAlert()
        alert.messageText = "PaperLens \(release.version) 이 나왔습니다"
        let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        alert.informativeText = "지금 버전은 \(current) 입니다." + (notes.isEmpty ? "" : "\n\n" + String(notes.prefix(600)))
            + "\n\n\"지금 업데이트\"를 누르면 새 버전을 받아 이 앱을 바꾸고 다시 엽니다. 라이브러리와 번역은 그대로 남습니다."
        alert.addButton(withTitle: "지금 업데이트")
        alert.addButton(withTitle: "나중에")
        alert.addButton(withTitle: "이 버전 건너뛰기")
        switch alert.runModal() {
        case .alertFirstButtonReturn: install(release)
        case .alertThirdButtonReturn: UserDefaults.standard.set(release.version, forKey: skippedKey)
        default: break
        }
    }

    // MARK: - In-place update

    private static var progressWindow: NSWindow?

    private static func showProgress(_ text: String) {
        if progressWindow == nil {
            let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 84), styleMask: [.titled], backing: .buffered, defer: false)
            w.title = "PaperLens 업데이트"
            let spinner = NSProgressIndicator(frame: NSRect(x: 20, y: 32, width: 20, height: 20))
            spinner.style = .spinning
            spinner.startAnimation(nil)
            let label = NSTextField(labelWithString: text)
            label.frame = NSRect(x: 52, y: 32, width: 270, height: 20)
            label.identifier = NSUserInterfaceItemIdentifier("label")
            w.contentView?.addSubview(spinner)
            w.contentView?.addSubview(label)
            w.center()
            w.isReleasedWhenClosed = false
            progressWindow = w
        }
        (progressWindow?.contentView?.subviews.first { $0.identifier?.rawValue == "label" } as? NSTextField)?.stringValue = text
        progressWindow?.makeKeyAndOrderFront(nil)
    }

    private static func install(_ release: Release) {
        Task {
            do {
                showProgress("새 버전을 받는 중...")
                let staged = try await stage(release)
                showProgress("앱을 바꾸고 다시 여는 중...")
                try swapAndRelaunch(staged: staged)
                NSLog("PaperLens update: swap scheduled, quitting")
                // A sheet or modal panel can hold up a normal quit; the swap script is already waiting.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
                NSApp.terminate(nil)
            } catch {
                progressWindow?.close()
                NSLog("PaperLens update failed: %@", error.localizedDescription)
                let alert = NSAlert()
                alert.messageText = "업데이트하지 못했습니다"
                alert.informativeText = error.localizedDescription + "\n\nDMG를 직접 받아 설치할 수도 있습니다."
                alert.addButton(withTitle: "DMG 받기")
                alert.addButton(withTitle: "닫기")
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(downloadURL) }
            }
        }
    }

    /// Downloads the release DMG and copies a checked PaperLens.app out of it. Returns the copy.
    private static func stage(_ release: Release) async throws -> URL {
        guard let asset = release.asset else { throw UpdateError.message("릴리스에 PaperLens.dmg 파일이 없습니다.") }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("PaperLensUpdate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        var request = URLRequest(url: asset, timeoutInterval: 120)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        if let token = release.token { request.setValue(token, forHTTPHeaderField: "Authorization") }
        let (downloaded, response) = try await URLSession.shared.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError.message("내려받기 실패 (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        let dmg = work.appendingPathComponent("PaperLens.dmg")
        try fm.moveItem(at: downloaded, to: dmg)

        let mount = work.appendingPathComponent("mount", isDirectory: true)
        try await run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path], "DMG를 열지 못했습니다")
        let staged = work.appendingPathComponent("PaperLens.app", isDirectory: true)
        do {
            try await run("/usr/bin/ditto", [mount.appendingPathComponent("PaperLens.app").path, staged.path], "앱을 꺼내지 못했습니다")
        } catch {
            _ = try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], "")
            throw error
        }
        _ = try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], "")
        try? fm.removeItem(at: dmg)

        // The copy must be this app, the announced version, and intact.
        let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist"))
        guard let id = info?["CFBundleIdentifier"] as? String, id == (Bundle.main.bundleIdentifier ?? id),
              let version = info?["CFBundleShortVersionString"] as? String, version == release.version else {
            throw UpdateError.message("받은 앱이 PaperLens \(release.version) 이 아닙니다.")
        }
        try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path], "받은 앱의 서명이 올바르지 않습니다")
        _ = try? await run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path], "")
        return staged
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String], _ failure: String) async throws -> String {
        let result = try await CLIRunner.run(executable: URL(fileURLWithPath: tool), arguments: arguments, timeout: 120)
        guard result.exitCode == 0 else {
            throw UpdateError.message(failure + ": " + result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        }
        return result.stdout
    }

    /// Starts a small shell script that waits for this app to quit, puts the new bundle in its place
    /// (the old one comes back if that fails) and opens it again.
    private static func swapAndRelaunch(staged: URL) throws {
        let target = Bundle.main.bundleURL
        guard target.pathExtension == "app" else { throw UpdateError.message("앱 묶음으로 실행 중이 아닙니다.") }
        if target.path.contains("/AppTranslocation/") {
            throw UpdateError.message("PaperLens를 Applications 폴더로 옮긴 뒤 다시 열어야 업데이트할 수 있습니다.")
        }
        guard FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            throw UpdateError.message("\(target.deletingLastPathComponent().path) 폴더에 쓸 권한이 없습니다.")
        }
        let work = staged.deletingLastPathComponent()
        let script = work.appendingPathComponent("swap.sh")
        let body = """
        #!/bin/sh
        PID="$1"; TARGET="$2"; STAGED="$3"; RELAUNCH="$4"; WORK="$5"
        i=0
        while kill -0 "$PID" 2>/dev/null && [ $i -lt 150 ]; do sleep 0.2; i=$((i+1)); done
        BACKUP="$WORK/old.app"
        mv "$TARGET" "$BACKUP" || exit 1
        if /usr/bin/ditto "$STAGED" "$TARGET"; then
            echo "swapped"
        else
            rm -rf "$TARGET"; mv "$BACKUP" "$TARGET"; echo "restored old app"
        fi
        [ "$RELAUNCH" = "1" ] && /usr/bin/open "$TARGET"
        cd /; rm -rf "$WORK"
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        // PAPERLENS_UPDATE_NO_RELAUNCH=1: swap only (tests).
        let relaunch = ProcessInfo.processInfo.environment["PAPERLENS_UPDATE_NO_RELAUNCH"] == "1" ? "0" : "1"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), target.path, staged.path, relaunch, work.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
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
        let assets = object["assets"] as? [[String: Any]] ?? []
        let asset = (assets.first { $0["name"] as? String == "PaperLens.dmg" }?["url"] as? String).flatMap(URL.init(string:))
        return Release(version: version, notes: object["body"] as? String ?? "", page: (object["html_url"] as? String).flatMap(URL.init(string:)),
                       asset: asset, token: request.value(forHTTPHeaderField: "Authorization"))
    }

    /// The GitHub CLI's token, if `gh` is installed and logged in.
    private static func githubToken() async -> String? {
        guard let gh = CLILocator.find("gh", override: nil),
              let result = try? await CLIRunner.run(executable: gh, arguments: ["auth", "token"], timeout: 10), result.exitCode == 0 else { return nil }
        let token = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }
}
