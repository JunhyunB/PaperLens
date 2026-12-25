import Foundation

/// How the sidebar is arranged (`folders.json`): one ordered list whose items are papers or folders.
/// Folders hold papers only (one level). Kept apart from `library.json`, so an older app version that
/// rewrites the library does not lose the arrangement.
public struct LibraryFolders: Codable, Hashable, Sendable {
    public struct Folder: Codable, Hashable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var collapsed: Bool
        public var papers: [String]

        public init(id: String = "f-" + UUID().uuidString.lowercased(), name: String, collapsed: Bool = false, papers: [String] = []) {
            self.id = id; self.name = name; self.collapsed = collapsed; self.papers = papers
        }
    }

    public enum Item: Hashable, Identifiable, Sendable {
        case paper(String)
        case folder(Folder)

        public var id: String {
            switch self {
            case .paper(let id): return id
            case .folder(let f): return f.id
            }
        }
    }

    public static let fileName = "folders.json"
    public var items: [Item]

    public init(items: [Item] = []) { self.items = items }

    // MARK: Reading

    public var folders: [Folder] { items.compactMap { if case .folder(let f) = $0 { return f } else { return nil } } }

    public func folder(_ id: String) -> Folder? { folders.first { $0.id == id } }

    /// The folder a paper is in, nil when it sits at the top level.
    public func folder(containing paper: String) -> Folder? { folders.first { $0.papers.contains(paper) } }

    // MARK: Changes

    /// Matches the arrangement to the papers that exist: unknown papers appear at the top (in the given
    /// order), papers that are gone and duplicates disappear.
    public mutating func reconcile(with papers: [String]) {
        let known = Set(papers)
        var seen = Set<String>()
        var out: [Item] = []
        for item in items {
            switch item {
            case .paper(let id):
                if known.contains(id), seen.insert(id).inserted { out.append(item) }
            case .folder(var f):
                f.papers = f.papers.filter { known.contains($0) && seen.insert($0).inserted }
                out.append(.folder(f))
            }
        }
        items = papers.filter { !seen.contains($0) }.map { .paper($0) } + out
    }

    /// Moves a paper into a folder (nil = top level). `index` is a position among the current children of
    /// the destination, counted before the paper is taken out (what a drop between two rows reports);
    /// nil = at the end of a folder, or at the top of the top level.
    public mutating func movePaper(_ paper: String, toFolder folderID: String?, at index: Int? = nil) {
        if let folderID, folder(folderID) == nil { return }
        var target = index
        if let folderID {
            if let at = index, let old = folder(folderID)?.papers.firstIndex(of: paper), old < at { target = at - 1 }
        } else if let at = index, let old = items.firstIndex(of: .paper(paper)), old < at {
            target = at - 1
        }
        take(paper)
        if let folderID {
            edit(folderID) { f in f.papers.insert(paper, at: min(max(0, target ?? f.papers.count), f.papers.count)) }
        } else {
            items.insert(.paper(paper), at: min(max(0, target ?? 0), items.count))
        }
    }

    public mutating func moveFolder(_ id: String, at index: Int) {
        guard let old = items.firstIndex(where: { $0.id == id }), case .folder = items[old] else { return }
        let item = items.remove(at: old)
        items.insert(item, at: min(max(0, old < index ? index - 1 : index), items.count))
    }

    /// Adds a folder at the top; `papers` are moved into it.
    @discardableResult
    public mutating func addFolder(name: String, papers: [String] = []) -> String {
        papers.forEach { take($0) }
        let f = Folder(name: name, papers: papers)
        items.insert(.folder(f), at: 0)
        return f.id
    }

    public mutating func rename(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        edit(id) { $0.name = trimmed }
    }

    public mutating func setCollapsed(_ collapsed: Bool, folder id: String) { edit(id) { $0.collapsed = collapsed } }

    public mutating func setAllCollapsed(_ collapsed: Bool) { folders.forEach { setCollapsed(collapsed, folder: $0.id) } }

    /// Removes the folder only; its papers take its place in the list.
    public mutating func removeFolder(_ id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }), case .folder(let f) = items[i] else { return }
        items.replaceSubrange(i...i, with: f.papers.map { .paper($0) })
    }

    private mutating func take(_ paper: String) {
        items.removeAll { $0 == .paper(paper) }
        for f in folders where f.papers.contains(paper) { edit(f.id) { $0.papers.removeAll { $0 == paper } } }
    }

    private mutating func edit(_ id: String, _ change: (inout Folder) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }), case .folder(var f) = items[i] else { return }
        change(&f)
        items[i] = .folder(f)
    }

    // MARK: File

    public static func load(from directory: URL) -> LibraryFolders {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return LibraryFolders() }
        if let value = try? JSONCoding.decoder.decode(LibraryFolders.self, from: data) { return value }
        JSONCoding.setAside(url)
        return LibraryFolders()
    }

    public func save(to directory: URL) throws {
        try JSONCoding.encoder.encode(self).write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

extension LibraryFolders.Item: Codable {
    private enum CodingKeys: String, CodingKey { case paper, folder }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try c.decodeIfPresent(String.self, forKey: .paper) { self = .paper(id) }
        else { self = .folder(try c.decode(LibraryFolders.Folder.self, forKey: .folder)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .paper(let id): try c.encode(id, forKey: .paper)
        case .folder(let f): try c.encode(f, forKey: .folder)
        }
    }
}

extension JSONCoding {
    /// A user file that cannot be read is renamed instead of being overwritten by the next save.
    static func setAside(_ url: URL) {
        let stamp = Int(Date().timeIntervalSince1970)
        let target = url.deletingPathExtension().appendingPathExtension("unreadable-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: target)
    }
}
