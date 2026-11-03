import Foundation

public struct ArxivID: Hashable, Sendable, CustomStringConvertible {
    /// "2404.16130" or old-style "hep-th/9901001"
    public let base: String
    public let version: Int?

    public init(base: String, version: Int? = nil) {
        self.base = base
        self.version = version
    }

    private static let newStyle = try! NSRegularExpression(pattern: "(?<![\\d.])(\\d{4}\\.\\d{4,5})(?:v(\\d+))?(?![\\d])")
    private static let oldStyle = try! NSRegularExpression(pattern: "([a-z][a-z\\-]+(?:\\.[A-Z]{2})?/\\d{7})(?:v(\\d+))?")

    /// Accepts a bare id, an id with version, or any arxiv.org / ar5iv URL (abs, pdf, html).
    public init?(parsing input: String) {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let range = NSRange(s.startIndex..., in: s)
        for regex in [Self.newStyle, Self.oldStyle] {
            guard let m = regex.firstMatch(in: s, range: range),
                  let baseRange = Range(m.range(at: 1), in: s) else { continue }
            var version: Int? = nil
            if m.range(at: 2).location != NSNotFound, let vr = Range(m.range(at: 2), in: s) {
                version = Int(s[vr])
            }
            self.init(base: String(s[baseRange]), version: version)
            return
        }
        return nil
    }

    public var description: String { version.map { "\(base)v\($0)" } ?? base }

    public var absURL: URL { URL(string: "https://arxiv.org/abs/\(description)")! }
    public var pdfURL: URL { URL(string: "https://arxiv.org/pdf/\(description)")! }
    public var htmlURL: URL { URL(string: "https://arxiv.org/html/\(description)")! }
    public var ar5ivURL: URL { URL(string: "https://ar5iv.labs.arxiv.org/html/\(base)")! }
    public var apiURL: URL { URL(string: "https://export.arxiv.org/api/query?id_list=\(base)")! }

    /// Safe for file and folder names.
    public var slug: String { base.replacingOccurrences(of: "/", with: "_") }
}
