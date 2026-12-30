import AppKit
import PaperLensCore

/// Takes the requests the `paperlens` command leaves in `<library>/requests` and adds those papers the
/// same way the add sheet does, without touching what is on screen.
@MainActor
final class CommandInbox {
    static let shared = CommandInbox()
    static let launchArgument = "--background"
    static var launchedByCommand: Bool { CommandLine.arguments.contains(launchArgument) }

    private var box: RequestBox?
    private var watcher: DispatchSourceFileSystemObject?
    /// Requests taken in this run (an answer may not be on disk yet when the folder changes again).
    private var taken: Set<String> = []

    func start() {
        let box = RequestBox(root: AppStore.shared.rootDirectory)
        do {
            try box.prepare()
            box.clean()
            try box.announce(pid: ProcessInfo.processInfo.processIdentifier, version: UpdateChecker.currentVersion ?? "dev")
        } catch {
            NSLog("PaperLens command inbox: %@", error.localizedDescription)
            return
        }
        self.box = box
        let fd = open(box.directory.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.takeNew() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            watcher = source
        }
        takeNew()
    }

    func stop() { box?.withdraw() }

    private func takeNew() {
        guard let box else { return }
        for request in box.pending() where taken.insert(request.id).inserted { handle(request, in: box) }
    }

    private func handle(_ request: AddRequest, in box: RequestBox) {
        let store = AppStore.shared
        // Taken: from here on the command waits for the outcome, not for the app.
        box.answer(request.id, AddReply(state: .importing))
        var folderID: String?
        var made = false
        if let name = request.folder {
            if let folder = store.folders.folder(named: name) {
                folderID = folder.id
            } else if request.createFolder {
                store.changeFolders { folderID = $0.addFolder(name: name.trimmingCharacters(in: .whitespacesAndNewlines)) }
                made = true
            } else {
                box.answer(request.id, AddReply(state: .failed, message: L("There is no folder named \"\(name)\"")))
                return
            }
        }
        let files = box.attachments(request.id)
        store.addPaper(request.input, .init(select: false, folder: folderID) { [folderID, made] outcome in
            @MainActor func reply(_ state: AddReply.State, _ id: String, _ message: String? = nil) {
                box.answer(request.id, AddReply(state: state, paperID: id, title: store.entry(id)?.title,
                                                folder: store.folders.folder(containing: id)?.name, message: message))
            }
            switch outcome {
            case .importing(let id): reply(.importing, id); return
            case .added(let id):
                var message = store.settings.autoTranslate ? L("Translation has started") : L("Translation has not started because automatic translation is off")
                if store.isWeb(id), let n = store.entry(id)?.total, n < 10 {
                    message += L("\n  Note: the page has only \(n, "paragraph"). It may be a sign-in or error page, so check the title.")
                }
                reply(.added, id, message)
            case .exists(let id): reply(.exists, id, store.entry(id)?.progressText)
            case .failed(let reason):
                // A folder made for this request alone goes with it.
                if made, let folderID, store.folders.folder(folderID)?.papers.isEmpty == true { store.changeFolders { $0.removeFolder(folderID) } }
                box.answer(request.id, AddReply(state: .failed, message: reason))
            }
            try? FileManager.default.removeItem(at: files)
        })
    }
}
