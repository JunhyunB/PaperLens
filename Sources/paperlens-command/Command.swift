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

    /// The language chosen in the app's settings.
    static func readLanguage() {
        let suite = env["PAPERLENS_DEFAULTS_SUITE"].flatMap { $0.isEmpty ? nil : $0 } ?? bundleID
        guard let data = UserDefaults(suiteName: suite)?.data(forKey: "paperlens.settings"),
              let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        UILanguage.current = (SettingsUpgrade.fill(stored)["uiLanguage"] as? String).flatMap(UILanguage.init(rawValue:)) ?? .en
    }

    static func main() async {
        setlinebuf(stdout)
        readLanguage()
        var args = Array(CommandLine.arguments.dropFirst())
        do {
            switch args.isEmpty ? "help" : args.removeFirst() {
            case "add": exit(try await add(args))
            case "list": try list(args)
            case "help", "-h", "--help": print(usage)
            case let other: throw Stop(message: L("Unknown command: \(other)\n\n\(usage)"), code: 2)
            }
        } catch let stop as Stop {
            fputs(stop.message + "\n", stderr)
            exit(stop.code)
        } catch {
            fputs(L("Error: \(error.localizedDescription)\n"), stderr)
            exit(1)
        }
    }

    static var usage: String { L("""
    paperlens: adds papers to the PaperLens app.

      paperlens add <paper>... [--folder name | --new-folder name]
          <paper>       arXiv ID or link, web page link, PDF link, or the path of a PDF file. Several can be given at once.
          --folder      puts the papers in a sidebar folder that is already there. With an unknown name nothing is added and the folders are listed.
          --new-folder  creates the folder first (or uses the one with that name).
      paperlens list [--folder name]
          Shows folders, papers and how far their translation is.

    When a paper has been added the app starts translating it, for as long as the app is open. If the app is closed it is opened in the background.
    Exit codes: 0 success (also for papers that were already there), 1 at least one failed, 2 wrong usage.
    """) }

    // MARK: Add

    static func add(_ args: [String]) async throws -> Int32 {
        var inputs: [String] = [], folder: String?, create = false
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--folder" || a == "--new-folder" {
                guard i + 1 < args.count, !args[i + 1].trimmingCharacters(in: .whitespaces).isEmpty else { throw Stop(message: L("\(a) needs a folder name after it."), code: 2) }
                guard folder == nil else { throw Stop(message: L("Only one folder can be given."), code: 2) }
                folder = args[i + 1]; create = a == "--new-folder"
                i += 2
            } else if a.hasPrefix("--") {
                throw Stop(message: L("Unknown option: \(a)\n\n\(usage)"), code: 2)
            } else { inputs.append(a); i += 1 }
        }
        guard !inputs.isEmpty else { throw Stop(message: L("Give at least one paper to add.\n\n\(usage)"), code: 2) }
        if let folder, !create { try requireFolder(folder) }

        let box = RequestBox(root: root)
        var waiting: [(input: String, id: String)] = []
        var failures = 0
        var ready: [AddRequest] = []
        for input in inputs {
            do { ready.append(try request(for: input, folder: folder, create: create, in: box)) }
            catch let stop as Stop { failures += 1; print(L("Failed: \(input)\n  \(stop.message)")) }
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
                    print(L("Adding: \(label)\n  This is taking a while. The app is still working on it, so don't add it again. Check with `paperlens list`."))
                } else if (reply == nil && elapsed > answerWait) || box.runningApp() == nil {
                    failures += 1
                    print(L("Failed: \(label)\n  ") + (box.runningApp() == nil ? L("PaperLens quit while the paper was being added.") : L("PaperLens is not responding.")))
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
        throw Stop(message: L("Not added, because there is no folder named \"\(name)\".\n")
                   + (names.isEmpty ? L("There are no folders yet.") : L("Folders: ") + names.joined(separator: ", "))
                   + L("\nTo create it, use --new-folder \"\(name)\""))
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
                  let head = try? handle.read(upToCount: 1024), head.range(of: Data("%PDF".utf8)) != nil else { throw Stop(message: L("Not a PDF file, or it can't be read.")) }
            let files = box.attachments(request.id)
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            let name = file.pathExtension.lowercased() == "pdf" ? file.lastPathComponent : file.lastPathComponent + ".pdf"
            let copy = files.appendingPathComponent(name)
            try FileManager.default.copyItem(at: file, to: copy)
            request.input = copy.path
            return request
        }
        guard !input.lowercased().hasSuffix(".pdf"), ArxivID(parsing: input) != nil else {
            throw Stop(message: input.lowercased().hasSuffix(".pdf") ? L("No such file.") : L("Not an arXiv ID, a link or a PDF file."))
        }
        return request
    }

    static func label(_ input: String) -> String { input.hasPrefix("/") ? (input as NSString).lastPathComponent : input }

    static func describe(_ reply: AddReply, input: String) -> String {
        let place = reply.folder.map { L("folder \($0)") } ?? L("no folder")
        switch reply.state {
        case .added: return L("Added: \(reply.title ?? input)\n  In: \(place). \(reply.message ?? "")")
        case .exists: return L("Already there: \(reply.title ?? input)\n  In: \(place). Status: \(reply.message ?? "")")
        case .importing, .failed: return L("Failed: \(input)\n  \(reply.message ?? L("unknown reason"))")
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
            throw Stop(message: L("The running PaperLens is an older version that does not know this command. Quit the app, open it again and retry."))
        }
        guard let app = appURL() else { throw Stop(message: L("The PaperLens app was not found.")) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.arguments = ["--background"]
        if custom {
            config.createsNewApplicationInstance = true
            config.environment = env.filter { $0.key.hasPrefix("PAPERLENS_") }
        }
        do { _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config) }
        catch { throw Stop(message: L("Couldn't open the PaperLens app: \(error.localizedDescription)")) }
        for _ in 0..<120 {
            if box.runningApp() != nil { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw Stop(message: L("The PaperLens app was opened but does not respond."))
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
            guard i + 1 < args.count else { throw Stop(message: L("--folder needs a folder name after it."), code: 2) }
            only = args[i + 1]
            try requireListed(args[i + 1])
        } else if let extra = args.first { throw Stop(message: L("Unknown option: \(extra)"), code: 2) }

        let entries = LibraryEntry.loadAll(from: root).sorted { $0.addedAt > $1.addedAt }
        var folders = LibraryFolders.load(from: root)
        folders.reconcile(with: entries.map(\.id))
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let running = RequestBox(root: root).runningApp() != nil
            || !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty

        func line(_ id: String) -> String? {
            guard let e = byID[id] else { return nil }
            var status = e.progressText
            if !running, e.status == .translating || e.status == .importing { status = L("Stopped \(e.done)/\(e.total) (the app is closed)") }
            return "  - \(e.title) [\(status)]"
        }
        func section(_ title: String, _ ids: [String]) {
            print(L("\(title) (\(ids.count, "paper"))"))
            ids.compactMap(line).forEach { print($0) }
        }
        if let only {
            if let f = folders.folder(named: only) { section(f.name, f.papers) }
            return
        }
        for f in folders.folders { section(L("Folder ") + f.name, f.papers) }
        let loose = folders.items.compactMap { item -> String? in if case .paper(let id) = item { return id } else { return nil } }
        section(folders.folders.isEmpty ? L("No folder") : L("no folder"), loose)
    }

    static func requireListed(_ name: String) throws {
        let folders = LibraryFolders.load(from: root)
        guard folders.folder(named: name) == nil else { return }
        throw Stop(message: L("There is no folder named \"\(name)\". Folders: ") + (folders.folders.isEmpty ? L("none") : folders.folders.map(\.name).joined(separator: ", ")))
    }
}
