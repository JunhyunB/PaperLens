import Foundation

/// Copies of papers in an ordinary folder, for people without Obsidian:
/// `<root>/<sidebar folder>/<paper title>/Translation.md, paper.pdf, Translation.pdf, figures/`.
/// The originals are in the app's library. A copy that was moved or deleted by hand is made again on the next save.
public struct PlainFolder: Sendable {
    public static let textFile = "Translation.md"
    public static let sourceFile = "paper.pdf"
    /// Papers that keep the look of their PDF.
    public static let translatedFile = "Translation.pdf"

    public var root: URL

    public init(root: URL) { self.root = root }

    /// Writes the copy and returns where it is, relative to the root.
    /// - folder: the sidebar folder the paper is in. last: what the last save returned.
    public func save(_ document: PaperDocument, from directory: URL, folder: String?, last: String?) throws -> String {
        let fm = FileManager.default
        let path = try place(document.paper, folder: folder, last: last)
        let target = root.appendingPathComponent(path, isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        Self.setOwner(document.paper.id, of: target)

        let figures = directory.appendingPathComponent(PaperDocument.figuresDirectoryName)
        let names = (try? fm.contentsOfDirectory(atPath: figures.path))?.filter { !$0.hasPrefix(".") } ?? []
        try addFigures(names.map { "\(PaperDocument.figuresDirectoryName)/\($0)" }, to: path, from: directory)
        if let pdf = document.paper.meta.pdfPath {
            try VaultExporter.syncFile(from: directory.appendingPathComponent(pdf), to: target.appendingPathComponent(Self.sourceFile))
        }
        if document.paper.meta.layoutPath != nil {
            try VaultExporter.syncFile(from: directory.appendingPathComponent(TranslatedPDFRenderer.pdfFileName), to: target.appendingPathComponent(Self.translatedFile))
        }
        try MarkdownRenderer.renderPlain(document: document).write(to: target.appendingPathComponent(Self.textFile), atomically: true, encoding: .utf8)
        return path
    }

    /// Puts figures that came later into a copy that is there.
    public func addFigures(_ paths: [String], to path: String, from directory: URL) throws {
        let target = root.appendingPathComponent(path, isDirectory: true)
        guard !paths.isEmpty, Self.isDirectory(target) else { return }
        try FileManager.default.createDirectory(at: target.appendingPathComponent(PaperDocument.figuresDirectoryName), withIntermediateDirectories: true)
        for p in paths { try VaultExporter.syncFile(from: directory.appendingPathComponent(p), to: target.appendingPathComponent(p)) }
    }

    /// Moves a copy into the folder named like a sidebar folder (nil = the top). nil: there is no copy at `path`.
    public func move(_ path: String, toFolder folder: String?) throws -> String? {
        guard Self.isDirectory(root.appendingPathComponent(path)) else { return nil }
        let parent = folder.map(Self.fileName) ?? ""
        guard Self.parent(of: path) != parent else { return path }
        let target = free(Self.join(parent, (path as NSString).lastPathComponent), for: nil)
        if !parent.isEmpty { try FileManager.default.createDirectory(at: root.appendingPathComponent(parent), withIntermediateDirectories: true) }
        try FileManager.default.moveItem(at: root.appendingPathComponent(path), to: root.appendingPathComponent(target))
        return target
    }

    /// Renames the folder as a whole, with whatever else is in it. False when that cannot be done
    /// (there is none, or one with the new name is there): then the papers move one by one.
    public func renameFolder(_ old: String, to new: String) throws -> Bool {
        let from = Self.fileName(old), to = Self.fileName(new), fm = FileManager.default
        let source = root.appendingPathComponent(from), target = root.appendingPathComponent(to)
        guard from != to, Self.isDirectory(source) else { return false }
        if from.lowercased() == to.lowercased() {
            // On most Macs "ai" and "AI" are the same folder: by way of another name.
            let between = root.appendingPathComponent(".\(UUID().uuidString)")
            try fm.moveItem(at: source, to: between)
            try fm.moveItem(at: between, to: target)
            return true
        }
        guard !fm.fileExists(atPath: target.path) else { return false }
        try fm.moveItem(at: source, to: target)
        return true
    }

    /// Where a path is once its folder was renamed as a whole.
    public static func renamed(_ path: String, folder old: String, to new: String) -> String {
        parent(of: path) == fileName(old) ? join(fileName(new), (path as NSString).lastPathComponent) : path
    }

    /// Takes away a folder that no sidebar folder stands for any more, unless something is in it.
    public func removeIfEmpty(folder: String) {
        let url = root.appendingPathComponent(Self.fileName(folder))
        guard Self.isDirectory(url), let names = try? FileManager.default.contentsOfDirectory(atPath: url.path), names.allSatisfy({ $0 == ".DS_Store" }) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Names

    /// The copy there is, in the right folder; else a new place named after the paper.
    private func place(_ paper: Paper, folder: String?, last: String?) throws -> String {
        if let last, let there = try move(last, toFolder: folder) { return there }
        return free(Self.join(folder.map(Self.fileName) ?? "", VaultExporter.slug(for: paper)), for: paper.id)
    }

    /// The path itself, or with " (2)", " (3)" when something else has that name. A copy of the same paper is not something else.
    private func free(_ path: String, for paper: String?) -> String {
        var candidate = path, n = 2
        while FileManager.default.fileExists(atPath: root.appendingPathComponent(candidate).path) {
            if let paper, Self.owner(of: root.appendingPathComponent(candidate)) == paper { break }
            candidate = "\(path) (\(n))"
            n += 1
        }
        return candidate
    }

    /// A sidebar name as the name of a real folder.
    static func fileName(_ name: String) -> String {
        let safe = String(name.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 })
        let trimmed = TextNormalizer.collapseWhitespace(safe).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return trimmed.isEmpty ? "Folder" : String(trimmed.prefix(100))
    }

    private static func join(_ parent: String, _ name: String) -> String { parent.isEmpty ? name : "\(parent)/\(name)" }

    static func parent(of path: String) -> String { (path as NSString).deletingLastPathComponent }

    private static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    // MARK: Whose copy it is

    /// Kept on the folder itself, out of sight, so that a paper deleted in the app and added again finds its copy.
    private static let ownerKey = "kr.sangjin.paperlens.paper"

    static func setOwner(_ paper: String, of url: URL) {
        let bytes = Array(paper.utf8)
        setxattr(url.path, ownerKey, bytes, bytes.count, 0, 0)
    }

    static func owner(of url: URL) -> String? {
        var bytes = [UInt8](repeating: 0, count: 512)
        let n = getxattr(url.path, ownerKey, &bytes, bytes.count, 0, 0)
        return n > 0 ? String(decoding: bytes.prefix(n), as: UTF8.self) : nil
    }
}
