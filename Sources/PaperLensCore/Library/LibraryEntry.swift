import Foundation

/// One paper in the library (`library.json`). Only the app writes that file; the `paperlens` command reads it.
public struct LibraryEntry: Codable, Identifiable, Hashable, Sendable {
    public enum Status: Codable, Hashable, Sendable {
        case importing
        case translating
        case ready
        case failed(String)
    }

    public static let fileName = "library.json"

    public var id: String
    public var title: String
    public var arxivId: String?
    public var directoryName: String
    public var addedAt: Date
    public var status: Status
    public var done = 0
    public var total = 0
    public var failed = 0
    public var vaultNotePath: String?
    /// Where the copy in the plain folder is, relative to that folder.
    public var filesPath: String?
    /// Layout-preserving PDF paper (layout.json + translated.pdf).
    public var layout: Bool?
    /// Web page translated in place (web.json).
    public var web: Bool?

    public init(id: String, title: String, arxivId: String?, directoryName: String, addedAt: Date, status: Status) {
        self.id = id; self.title = title; self.arxivId = arxivId
        self.directoryName = directoryName; self.addedAt = addedAt; self.status = status
    }

    public static func loadAll(from root: URL) -> [LibraryEntry] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(fileName)) else { return [] }
        return (try? JSONCoding.decoder.decode([LibraryEntry].self, from: data)) ?? []
    }

    public var progressText: String {
        switch status {
        case .importing: return L("Adding")
        case .translating: return L("Translating \(done)/\(total)")
        case .ready:
            if total == 0 { return L("Not translated") }
            if failed > 0 { return L("\(done)/\(total) (\(failed) failed)") }
            return done == total ? L("Translated") : "\(done)/\(total)"
        case .failed(let msg): return L("Failed: \(msg)")
        }
    }
}
