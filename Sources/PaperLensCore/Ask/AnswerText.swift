import Foundation

/// An answer (Markdown with LaTeX) as text SwiftUI can show, for memos that keep one. The page of the "질문" tab
/// draws the real thing (chat.js); here bold, code and lists are enough, and formulas become readable letters.
public enum AnswerText {
    public static func hasMarkup(_ text: String) -> Bool {
        text.range(of: #"\*\*|`|\$[^$\s][^$\n]*\$|\$\$|\\[(\[]|(?m)^\s*(#{1,6} |[-*+] |> |\|.*\|\s*$)"#, options: .regularExpression) != nil
    }

    public static func readable(_ text: String) -> AttributedString {
        var out = AttributedString(), code = false, blank = true
        func line(_ s: AttributedString) {
            if !out.characters.isEmpty { out += AttributedString("\n") }
            out += s
            blank = s.characters.isEmpty
        }
        for raw in displayFormulas(text).components(separatedBy: "\n") {
            if raw.range(of: #"^\s*(```|~~~)"#, options: .regularExpression) != nil { code.toggle(); continue }
            if code { line(styled(raw, .code)); continue }
            var s = raw.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            // The line under a table's head, and rules.
            if s.range(of: #"^\s*(\|?(\s*:?-{3,}:?\s*\|)+\s*(:?-{3,}:?)?|([-*_]\s*){3,})\s*$"#, options: .regularExpression) != nil { continue }
            if s.isEmpty { if !blank { line(AttributedString()) }; continue }
            if let r = s.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                line(styled(String(inline(String(s[r.upperBound...])).characters), .stronglyEmphasized))
                continue
            }
            if s.range(of: #"^\s*\|.*\|$"#, options: .regularExpression) != nil {
                s = s.trimmingCharacters(in: CharacterSet(charactersIn: " |")).replacingOccurrences(of: #"\s*(?<!\\)\|\s*"#, with: " · ", options: .regularExpression)
            }
            s = s.replacingOccurrences(of: #"^(\s*)[-*+]\s+"#, with: "$1• ", options: .regularExpression)
                .replacingOccurrences(of: #"^\s*>\s?"#, with: "", options: .regularExpression)
            line(inline(s))
        }
        while out.characters.last == "\n" { out.characters.removeLast() }
        return out
    }

    /// `$$…$$` and `\[…\]` may run over several lines: each becomes one inline formula.
    private static func displayFormulas(_ text: String) -> String {
        replace(try! NSRegularExpression(pattern: #"\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]"#), in: text) { g in
            "$" + TextNormalizer.collapseWhitespace(g[1] ?? g[2] ?? "") + "$"
        }
    }

    private static let marks = try! NSRegularExpression(pattern:
        #"`([^`]+)`|\$(?!\s)([^$\n]+?)(?<!\s)\$(?!\d)|\\\((.+?)\\\)|\*\*(?=[^\s*])(.+?)(?<!\s)\*\*(?!\*)|(?<![\w*])\*(?=[^\s*])([^*]+?)(?<!\s)\*(?![\w*])|\[([^\]]+)\]\(([^)\s]+)\)|\\([$*_`#|~\[\]])"#)

    private static func inline(_ text: String) -> AttributedString {
        var out = AttributedString(), at = text.startIndex
        for m in marks.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(m.range, in: text) else { continue }
            func group(_ i: Int) -> String? { Range(m.range(at: i), in: text).map { String(text[$0]) } }
            out += AttributedString(String(text[at..<whole.lowerBound]))
            if let code = group(1) { out += styled(code, .code) }
            else if let tex = group(2) ?? group(3) { out += AttributedString(LaTeXPlainText.render(tex)) }
            else if let bold = group(4) { out += styled(inline(bold), .stronglyEmphasized) }
            else if let slant = group(5) { out += styled(inline(slant), .emphasized) }
            else if let name = group(6) {
                var link = inline(name)
                if let url = group(7).flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased()) { link.link = url }
                out += link
            } else if let letter = group(8) { out += AttributedString(letter) }
            at = whole.upperBound
        }
        return out + AttributedString(String(text[at...]))
    }

    private static func styled(_ text: String, _ intent: InlinePresentationIntent) -> AttributedString { styled(AttributedString(text), intent) }

    private static func styled(_ text: AttributedString, _ intent: InlinePresentationIntent) -> AttributedString {
        var out = text
        for run in text.runs { out[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(intent) }
        return out
    }

    private static func replace(_ rule: NSRegularExpression, in text: String, _ with: ([String?]) -> String) -> String {
        var out = "", at = text.startIndex
        for m in rule.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(m.range, in: text) else { continue }
            out += text[at..<whole.lowerBound] + with((0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } })
            at = whole.upperBound
        }
        return out + text[at...]
    }
}
