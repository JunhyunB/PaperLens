import AppKit
import PaperLensCore

/// `paperlens`: adds papers to the PaperLens app from a terminal (mostly run by an agent).
/// It never writes the library itself; it leaves a request the running app picks up (RequestBox).
@main
struct Command {
    /// Agents' shells often stop a command after 120 seconds: answer before that.
    static let importWait: TimeInterval = 90
    static let answerWait: TimeInterval = 25
    static let bundleID = "kr.sangjin.paperlens"

    static let env = ProcessInfo.processInfo.environment
    static let root: URL = {
        if let override = env["PAPERLENS_ROOT"], !override.isEmpty { return URL(fileURLWithPath: override, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PaperLens", isDirectory: true)
    }()

    struct Stop: Error { var message: String; var code: Int32 = 1 }

    static func main() async {
        setlinebuf(stdout)
        var args = Array(CommandLine.arguments.dropFirst())
        do {
            switch args.isEmpty ? "help" : args.removeFirst() {
            case "add": exit(try await add(args))
            case "list": try list(args)
            case "help", "-h", "--help": print(usage)
            case let other: throw Stop(message: "모르는 명령입니다: \(other)\n\n\(usage)", code: 2)
            }
        } catch let stop as Stop {
            fputs(stop.message + "\n", stderr)
            exit(stop.code)
        } catch {
            fputs("오류: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static let usage = """
    paperlens: PaperLens 앱에 논문을 추가합니다.

      paperlens add <논문>... [--folder 이름 | --new-folder 이름]
          <논문>        arXiv 번호나 링크, 웹 페이지 링크, PDF 링크, PDF 파일 경로. 여러 개를 한 번에 줄 수 있습니다.
          --folder      이미 있는 사이드바 폴더에 넣습니다. 없는 이름이면 추가하지 않고 폴더 목록을 보여 줍니다.
          --new-folder  폴더를 새로 만들어 넣습니다 (같은 이름이 있으면 그 폴더).
      paperlens list [--folder 이름]
          폴더와 논문, 번역 진행 상태를 보여 줍니다.

    가져오기가 끝나면 앱이 번역을 시작하고, 번역은 앱이 켜져 있는 동안 진행됩니다. 앱이 꺼져 있으면 뒤에서 켭니다.
    끝 코드: 0 성공(이미 있던 논문 포함), 1 하나 이상 실패, 2 잘못된 사용.
    """

    // MARK: Add

    static func add(_ args: [String]) async throws -> Int32 {
        var inputs: [String] = [], folder: String?, create = false
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--folder" || a == "--new-folder" {
                guard i + 1 < args.count, !args[i + 1].trimmingCharacters(in: .whitespaces).isEmpty else { throw Stop(message: "\(a) 뒤에 폴더 이름이 필요합니다.", code: 2) }
                guard folder == nil else { throw Stop(message: "폴더는 하나만 정할 수 있습니다.", code: 2) }
                folder = args[i + 1]; create = a == "--new-folder"
                i += 2
            } else if a.hasPrefix("--") {
                throw Stop(message: "모르는 옵션입니다: \(a)\n\n\(usage)", code: 2)
            } else { inputs.append(a); i += 1 }
        }
        guard !inputs.isEmpty else { throw Stop(message: "추가할 논문을 적어 주세요.\n\n\(usage)", code: 2) }
        if let folder, !create { try requireFolder(folder) }

        let box = RequestBox(root: root)
        var waiting: [(input: String, id: String)] = []
        var failures = 0
        var ready: [AddRequest] = []
        for input in inputs {
            do { ready.append(try request(for: input, folder: folder, create: create, in: box)) }
            catch let stop as Stop { failures += 1; print("실패: \(input)\n  \(stop.message)") }
        }
        guard !ready.isEmpty else { return 1 }
        do {
            try await startApp(box)
        } catch {
            ready.forEach { box.close($0.id, keepAttachments: false) }
            throw error
        }
        for r in ready {
            try box.send(r)
            waiting.append((r.input, r.id))
        }

        let started = Date()
        while !waiting.isEmpty {
            try await Task.sleep(for: .milliseconds(250))
            let elapsed = Date().timeIntervalSince(started)
            waiting.removeAll { item in
                let reply = box.reply(to: item.id)
                let label = label(item.input)
                if let reply, reply.isFinal {
                    if reply.state == .failed { failures += 1 }
                    print(describe(reply, input: label))
                } else if reply != nil, elapsed > importWait {
                    print("가져오는 중: \(label)\n  시간이 걸리고 있습니다. 앱에서 계속 진행되니 다시 추가하지 말고 `paperlens list`로 확인하세요.")
                } else if (reply == nil && elapsed > answerWait) || box.runningApp() == nil {
                    failures += 1
                    print("실패: \(label)\n  " + (box.runningApp() == nil ? "가져오는 중에 PaperLens가 꺼졌습니다." : "PaperLens 앱이 응답하지 않습니다."))
                } else { return false }
                // The app is still reading the handed-over file while the import goes on.
                box.close(item.id, keepAttachments: reply?.state == .importing)
                return true
            }
        }
        return failures > 0 ? 1 : 0
    }

    static func requireFolder(_ name: String) throws {
        let folders = LibraryFolders.load(from: root)
        guard folders.folder(named: name) == nil else { return }
        let names = folders.folders.map(\.name)
        throw Stop(message: "\"\(name)\" 폴더가 없어서 추가하지 않았습니다.\n"
                   + (names.isEmpty ? "아직 폴더가 하나도 없습니다." : "있는 폴더: " + names.joined(separator: ", "))
                   + "\n새로 만들려면 --new-folder \"\(name)\"")
    }

    /// A PDF file is copied next to the request: the app may not be allowed to read the folder it is in.
    static func request(for input: String, folder: String?, create: Bool, in box: RequestBox) throws -> AddRequest {
        var request = AddRequest(input: input, folder: folder, createFolder: create)
        if let url = URL(string: input), url.scheme == "http" || url.scheme == "https" { return request }
        let path = input.hasPrefix("file://") ? (URL(string: input)?.path ?? input) : (input as NSString).expandingTildeInPath
        let file = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue, let handle = try? FileHandle(forReadingFrom: file),
                  let head = try? handle.read(upToCount: 1024), head.range(of: Data("%PDF".utf8)) != nil else { throw Stop(message: "PDF 파일이 아니거나 읽을 수 없습니다.") }
            let files = box.attachments(request.id)
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            let name = file.pathExtension.lowercased() == "pdf" ? file.lastPathComponent : file.lastPathComponent + ".pdf"
            let copy = files.appendingPathComponent(name)
            try FileManager.default.copyItem(at: file, to: copy)
            request.input = copy.path
            return request
        }
        guard !input.lowercased().hasSuffix(".pdf"), ArxivID(parsing: input) != nil else {
            throw Stop(message: input.lowercased().hasSuffix(".pdf") ? "파일이 없습니다." : "arXiv 번호, 링크, PDF 파일 중 어느 것도 아닙니다.")
        }
        return request
    }

    static func label(_ input: String) -> String { input.hasPrefix("/") ? (input as NSString).lastPathComponent : input }

    static func describe(_ reply: AddReply, input: String) -> String {
        let place = reply.folder.map { "\($0) 폴더" } ?? "폴더 밖"
        switch reply.state {
        case .added: return "추가됨: \(reply.title ?? input)\n  위치: \(place). \(reply.message ?? "")"
        case .exists: return "이미 있음: \(reply.title ?? input)\n  위치: \(place). 상태: \(reply.message ?? "")"
        case .importing, .failed: return "실패: \(input)\n  \(reply.message ?? "이유를 알 수 없습니다")"
        }
    }

    // MARK: App

    /// Starts PaperLens behind the current windows when it is not running.
    static func startApp(_ box: RequestBox) async throws {
        if box.runningApp() != nil { return }
        let custom = !(env["PAPERLENS_ROOT"] ?? "").isEmpty
        if !custom, !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            // It may have been opened a moment ago and not be ready yet.
            for _ in 0..<24 {
                try await Task.sleep(for: .milliseconds(250))
                if box.runningApp() != nil { return }
            }
            throw Stop(message: "켜져 있는 PaperLens가 이 명령을 모르는 이전 버전입니다. 앱을 끝냈다가 다시 연 뒤 시도하세요.")
        }
        guard let app = appURL() else { throw Stop(message: "PaperLens 앱을 찾지 못했습니다.") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.arguments = ["--background"]
        if custom {
            config.createsNewApplicationInstance = true
            config.environment = env.filter { $0.key.hasPrefix("PAPERLENS_") }
        }
        do { _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config) }
        catch { throw Stop(message: "PaperLens 앱을 켜지 못했습니다: \(error.localizedDescription)") }
        for _ in 0..<120 {
            if box.runningApp() != nil { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw Stop(message: "PaperLens 앱을 켰지만 응답이 없습니다.")
    }

    /// The app this command came with (PaperLens.app/Contents/Helpers/paperlens), else the installed one.
    static func appURL() -> URL? {
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if app.pathExtension == "app" { return app }
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    // MARK: List

    static func list(_ args: [String]) throws {
        var only: String?
        if let i = args.firstIndex(of: "--folder") {
            guard i + 1 < args.count else { throw Stop(message: "--folder 뒤에 폴더 이름이 필요합니다.", code: 2) }
            only = args[i + 1]
            try requireListed(args[i + 1])
        } else if let extra = args.first { throw Stop(message: "모르는 옵션입니다: \(extra)", code: 2) }

        let entries = LibraryEntry.loadAll(from: root).sorted { $0.addedAt > $1.addedAt }
        var folders = LibraryFolders.load(from: root)
        folders.reconcile(with: entries.map(\.id))
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let running = RequestBox(root: root).runningApp() != nil
            || !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty

        func line(_ id: String) -> String? {
            guard let e = byID[id] else { return nil }
            var status = e.progressText
            if !running, e.status == .translating || e.status == .importing { status = "멈춤 \(e.done)/\(e.total) (앱이 꺼져 있음)" }
            return "  - \(e.title) [\(status)]"
        }
        func section(_ title: String, _ ids: [String]) {
            print("\(title) (\(ids.count)편)")
            ids.compactMap(line).forEach { print($0) }
        }
        if let only {
            if let f = folders.folder(named: only) { section(f.name, f.papers) }
            return
        }
        for f in folders.folders { section("폴더 " + f.name, f.papers) }
        let loose = folders.items.compactMap { item -> String? in if case .paper(let id) = item { return id } else { return nil } }
        section(folders.folders.isEmpty ? "폴더 없음" : "폴더 밖", loose)
    }

    static func requireListed(_ name: String) throws {
        let folders = LibraryFolders.load(from: root)
        guard folders.folder(named: name) == nil else { return }
        throw Stop(message: "\"\(name)\" 폴더가 없습니다. 있는 폴더: " + (folders.folders.isEmpty ? "없음" : folders.folders.map(\.name).joined(separator: ", ")))
    }
}
