import Foundation
import NaturalLanguage

/// Splits English academic prose into sentences. Inline math must already be replaced by
/// placeholders (no periods inside), see `MathPlaceholder`.
public struct SentenceSplitter: Sendable {
    public init() {}

    public func split(_ text: String) -> [String] {
        let normalized = TextNormalizer.collapseWhitespace(text)
        guard !normalized.isEmpty else { return [] }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.setLanguage(.english)
        tokenizer.string = normalized

        var parts: [String] = []
        tokenizer.enumerateTokens(in: normalized.startIndex..<normalized.endIndex) { range, _ in
            let piece = normalized[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { parts.append(piece) }
            return true
        }
        return merge(parts)
    }

    /// Abbreviations that end with a period but do not end a sentence.
    static let abbreviations: [String] = [
        "et al.", "e.g.", "i.e.", "cf.", "vs.", "fig.", "figs.", "eq.", "eqs.", "sec.", "secs.",
        "tab.", "no.", "nos.", "approx.", "resp.", "etc.", "ref.", "refs.", "ch.", "pp.", "vol.",
        "dr.", "prof.", "mr.", "ms.", "mrs.", "st.", "w.r.t.", "a.k.a.", "viz.", "ca.", "al.",
        "appendix.", "thm.", "lem.", "prop.", "def.", "alg.", "eqn.", "eqns.", "tbl.", "col.",
    ]

    func merge(_ parts: [String]) -> [String] {
        var out: [String] = []
        for part in parts {
            if let last = out.last, shouldMerge(previous: last, next: part) {
                out[out.count - 1] = last + " " + part
            } else {
                out.append(part)
            }
        }
        return out
    }

    func shouldMerge(previous: String, next: String) -> Bool {
        // A real sentence starts with an uppercase letter, a digit, a placeholder, a quote or a bracket.
        if let first = next.first, first.isLetter, first.isLowercase { return true }

        // Previous ends with a known abbreviation ("et al.", "Fig.", ...).
        let lower = previous.lowercased()
        for abbr in Self.abbreviations where lower.hasSuffix(abbr) {
            let start = lower.index(lower.endIndex, offsetBy: -abbr.count)
            if start == lower.startIndex { return true }
            let before = lower[lower.index(before: start)]
            if !before.isLetter { return true }
        }

        // Previous ends with a single-letter initial like "A." or "J." (names, enumerations).
        if previous.hasSuffix("."), previous.count >= 2 {
            let body = previous.dropLast()
            if let initial = body.last, initial.isUppercase {
                if body.count == 1 { return true }
                let beforeInitial = body[body.index(body.endIndex, offsetBy: -2)]
                if !beforeInitial.isLetter { return true }
            }
        }

        // Tiny fragments are never sentences on their own.
        if previous.count <= 3 || next.count <= 2 { return true }

        // "...)" or "..." followed by closing punctuation only.
        if next.allSatisfy({ !$0.isLetter && !$0.isNumber }) { return true }

        return false
    }
}
