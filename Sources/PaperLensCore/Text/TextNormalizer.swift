import Foundation

public enum TextNormalizer {
    private static let whitespace = try! NSRegularExpression(pattern: "[\\s\\x{00A0}\\x{2009}\\x{200B}]+")
    private static let spaceBeforePunct = try! NSRegularExpression(pattern: "\\s+([,.;:!?)\\]])")
    private static let spaceAfterOpen = try! NSRegularExpression(pattern: "([(\\[])\\s+")

    /// Collapse all whitespace (including nbsp, thin space, newlines) to single spaces and trim.
    public static func collapseWhitespace(_ text: String) -> String {
        var s = text
        s = whitespace.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        s = spaceBeforePunct.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1")
        s = spaceAfterOpen.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1")
        // LaTeXML renders some citation styles as "Lewis et al.,, 2020".
        s = s.replacingOccurrences(of: ",,", with: ",")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum MathPlaceholder {
    public static let open = "⟦"
    public static let close = "⟧"
    private static let regex = try! NSRegularExpression(pattern: "⟦(m\\d+)⟧")

    public static func make(_ id: String) -> String { open + id + close }

    /// Placeholder ids ("m12") that appear in the text, in order.
    public static func ids(in text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            Range(m.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}
