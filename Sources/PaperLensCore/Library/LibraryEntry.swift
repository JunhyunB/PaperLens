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
        case .importing: return "가져오는 중"
        case .translating: return "번역 중 \(done)/\(total)"
        case .ready:
            if total == 0 { return "번역 전" }
            if failed > 0 { return "\(done)/\(total) (실패 \(failed))" }
            return done == total ? "번역 완료" : "\(done)/\(total)"
        case .failed(let msg): return "실패: \(msg)"
        }
    }
}
