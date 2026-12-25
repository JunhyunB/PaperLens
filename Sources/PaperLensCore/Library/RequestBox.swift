import Foundation

/// "Add this paper", left by the `paperlens` command for the running app.
public struct AddRequest: Codable, Hashable, Sendable {
    public var id: String
    /// arXiv id or link, web page link, PDF link, or the absolute path of a PDF file.
    public var input: String
    /// Name of the sidebar folder to put the paper in.
    public var folder: String?
    /// Make that folder when there is none with this name.
    public var createFolder: Bool
    public var createdAt: Date

    public init(id: String = UUID().uuidString.lowercased(), input: String, folder: String? = nil,
                createFolder: Bool = false, createdAt: Date = Date()) {
        self.id = id; self.input = input; self.folder = folder; self.createFolder = createFolder; self.createdAt = createdAt
    }
}

/// The app's answer. It is written once when the import starts and again when the outcome is known.
public struct AddReply: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case importing, added, exists, failed }

    public var state: State
    public var paperID: String?
    public var title: String?
    /// Folder the paper is in now, nil at the top level.
    public var folder: String?
    /// Reason of a failure, or a remark (translation state).
    public var message: String?

    public init(state: State, paperID: String? = nil, title: String? = nil, folder: String? = nil, message: String? = nil) {
        self.state = state; self.paperID = paperID; self.title = title; self.folder = folder; self.message = message
    }

    public var isFinal: Bool { state != .importing }
}

/// `<root>/requests`: the mailbox between the `paperlens` command and the app. The app keeps the library in
/// memory and rewrites `library.json` as a whole, so nothing else may write that file.
public struct RequestBox: Sendable {
    public struct AppMark: Codable, Sendable {
        public var pid: Int32
        public var version: String
    }

    /// An unanswered request older than this is dropped: nobody is waiting for it any more.
    public static let lifetime: TimeInterval = 600

    public let directory: URL

    public init(root: URL) { directory = root.appendingPathComponent("requests", isDirectory: true) }

    private func requestURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).request.json") }
    private func replyURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).reply.json") }
    private var markURL: URL { directory.appendingPathComponent("app.json") }
    /// Files handed over with a request (a PDF the app may not be allowed to read where it is).
    public func attachments(_ id: String) -> URL { directory.appendingPathComponent("\(id).files", isDirectory: true) }

    public func prepare() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    // MARK: Command side

    public func send(_ request: AddRequest) throws {
        try prepare()
        try JSONCoding.encoder.encode(request).write(to: requestURL(request.id), options: .atomic)
    }

    public func reply(to id: String) -> AddReply? {
        (try? Data(contentsOf: replyURL(id))).flatMap { try? JSONCoding.decoder.decode(AddReply.self, from: $0) }
    }

    /// The command stops waiting: take the request back. The app keeps the files it is still importing from.
    public func close(_ id: String, keepAttachments: Bool) {
        try? FileManager.default.removeItem(at: requestURL(id))
        try? FileManager.default.removeItem(at: replyURL(id))
        if !keepAttachments { try? FileManager.default.removeItem(at: attachments(id)) }
    }

    /// The app that reads this mailbox, if it is running.
    public func runningApp() -> AppMark? {
        guard let data = try? Data(contentsOf: markURL), let mark = try? JSONCoding.decoder.decode(AppMark.self, from: data),
              kill(mark.pid, 0) == 0 else { return nil }
        return mark
    }

    // MARK: App side

    public func announce(pid: Int32, version: String) throws {
        try JSONCoding.encoder.encode(AppMark(pid: pid, version: version)).write(to: markURL, options: .atomic)
    }

    public func withdraw() { try? FileManager.default.removeItem(at: markURL) }

    /// Requests without an answer, oldest first.
    public func pending(now: Date = Date()) -> [AddRequest] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".request.json") }
            .compactMap { try? Data(contentsOf: directory.appendingPathComponent($0)) }
            .compactMap { try? JSONCoding.decoder.decode(AddRequest.self, from: $0) }
            .filter { now.timeIntervalSince($0.createdAt) < Self.lifetime && reply(to: $0.id) == nil }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// Answers a request, unless the command has already gone.
    public func answer(_ id: String, _ reply: AddReply) {
        guard FileManager.default.fileExists(atPath: requestURL(id).path) else { return }
        try? JSONCoding.encoder.encode(reply).write(to: replyURL(id), options: .atomic)
    }

    /// Removes what commands that were stopped left behind.
    public func clean(now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in files where url.lastPathComponent != markURL.lastPathComponent {
            let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(changed) > Self.lifetime { try? FileManager.default.removeItem(at: url) }
        }
    }
}

extension LibraryFolders {
    /// The folder with this name (case and surrounding spaces do not matter).
    public func folder(named name: String) -> Folder? {
        func key(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased() }
        return folders.first { key($0.name) == key(name) }
    }
}
