import Foundation

/// Finds a sentence inside a PDF page's text layer despite hyphenated line breaks, ligatures,
/// quote variants and irregular whitespace. Works on UTF-16 offsets so the result can be turned
/// into a PDFKit selection with `PDFPage.selection(for: NSRange)`.
public struct NormalizedText {
    /// Normalized text (lowercase, no hyphens, single spaces, ligatures expanded).
    public let normalized: String
    /// For each UTF-16 unit of `normalized`, the UTF-16 offset in the original text.
    public let map: [Int]
    public let originalCount: Int

    private static let ligatures: [UInt16: String] = [
        0xFB00: "ff", 0xFB01: "fi", 0xFB02: "fl", 0xFB03: "ffi", 0xFB04: "ffl", 0xFB05: "st", 0xFB06: "st",
    ]
    private static let hyphens: Set<UInt16> = [0x2D, 0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2212, 0x00AD]
    private static let quotes: [UInt16: UInt16] = [0x2018: 0x27, 0x2019: 0x27, 0x201C: 0x22, 0x201D: 0x22, 0x00B4: 0x27]

    public init(_ original: String) {
        let units = Array(original.utf16)
        var norm: [UInt16] = []
        var map: [Int] = []
        norm.reserveCapacity(units.count)
        map.reserveCapacity(units.count)

        func isSpace(_ u: UInt16) -> Bool {
            u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D || u == 0x0C || u == 0x0B || u == 0xA0 || u == 0x2009 || u == 0x200B
        }
        func append(_ u: UInt16, at index: Int) {
            norm.append(u)
            map.append(index)
        }

        var i = 0
        while i < units.count {
            let u = units[i]
            if let rep = Self.ligatures[u] {
                for c in rep.utf16 { append(c, at: i) }
                i += 1
                continue
            }
            if Self.hyphens.contains(u) {
                // Dropped entirely, so "position-wise" matches "positionwise". When the hyphen ends a line
                // ("interpretabil-\nity"), the line break is swallowed too so the word is joined.
                var j = i + 1
                var sawLineBreak = false
                while j < units.count, isSpace(units[j]) {
                    if units[j] == 0x0A || units[j] == 0x0D { sawLineBreak = true }
                    j += 1
                }
                i = sawLineBreak ? j : i + 1
                continue
            }
            if isSpace(u) {
                if norm.last != 0x20 { append(0x20, at: i) }
                i += 1
                continue
            }
            if let q = Self.quotes[u] {
                append(q, at: i)
                i += 1
                continue
            }
            // ASCII lowercase; other scripts are left as they are.
            if u >= 0x41, u <= 0x5A { append(u + 32, at: i) } else { append(u, at: i) }
            i += 1
        }
        // Trim a leading space.
        if norm.first == 0x20 { norm.removeFirst(); map.removeFirst() }
        self.normalized = String(utf16CodeUnits: norm, count: norm.count)
        self.map = map
        self.originalCount = units.count
    }

    /// Normalizes a query the same way (and trims it).
    public static func normalizeQuery(_ query: String) -> String {
        NormalizedText(query).normalized.trimmingCharacters(in: .whitespaces)
    }

    /// Range in the ORIGINAL text (UTF-16 offsets) of the first occurrence of the normalized query.
    public func find(_ query: String) -> NSRange? {
        let q = Self.normalizeQuery(query)
        guard !q.isEmpty, let r = normalized.range(of: q) else { return nil }
        let ns = NSRange(r, in: normalized)
        guard ns.location < map.count else { return nil }
        let start = map[ns.location]
        let lastIndex = min(map.count - 1, ns.location + ns.length - 1)
        let end = map[lastIndex] + 1
        return NSRange(location: start, length: max(1, end - start))
    }
}

public enum PDFTextLocator {
    /// Progressively shorter forms of a sentence to try: whole, leading word windows, a middle window.
    public static func attempts(for sentence: String) -> [String] {
        let cleaned = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = cleaned.split(separator: " ").map(String.init)
        var out: [String] = [cleaned]
        for n in [14, 10, 7, 5, 4] where words.count > n { out.append(words.prefix(n).joined(separator: " ")) }
        if words.count > 8 { out.append(words.dropFirst(words.count / 2).prefix(6).joined(separator: " ")) }
        return out.filter { $0.count >= 10 || $0 == cleaned }
    }
}
