import Foundation

public enum AlignmentValidator {
    public enum Verdict: Equatable, Sendable {
        case valid
        case invalid(String)
    }

    /// Normalizes sloppy ids the model may emit ("s1", "1", " p3-s1 ") to the paragraph's real ids.
    public static func normalized(_ sentences: [TranslatedSentence], paragraph: Paragraph) -> [TranslatedSentence] {
        sentences.map { s in
            let src = s.src.map { raw -> String in
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if paragraph.sentenceIDs.contains(t) { return t }
                if let n = Int(t) { return "\(paragraph.id)-s\(n)" }
                if t.hasPrefix("s"), let n = Int(t.dropFirst()) { return "\(paragraph.id)-s\(n)" }
                return t
            }
            return TranslatedSentence(src: src, ko: s.ko.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public static func validate(_ sentences: [TranslatedSentence], paragraph: Paragraph) -> Verdict {
        guard !sentences.isEmpty else { return .invalid("no sentences") }
        let expected = paragraph.sentenceIDs
        var seen: [String: Int] = [:]
        for s in sentences {
            if s.ko.isEmpty { return .invalid("empty translation") }
            if s.src.isEmpty { return .invalid("sentence without src ids") }
            for id in s.src { seen[id, default: 0] += 1 }
        }
        for id in expected where seen[id] != 1 { return .invalid("coverage \(id)=\(seen[id] ?? 0)") }
        for id in seen.keys where !expected.contains(id) { return .invalid("unknown id \(id)") }

        let sourcePlaceholders = Set(MathPlaceholder.ids(in: paragraph.text))
        let targetPlaceholders = Set(sentences.flatMap { MathPlaceholder.ids(in: $0.ko) })
        if sourcePlaceholders != targetPlaceholders {
            return .invalid("math placeholders mismatch (\(sourcePlaceholders.count) vs \(targetPlaceholders.count))")
        }
        return .valid
    }
}

public enum Batcher {
    /// Groups paragraphs in order so that each batch stays under the size limits.
    public static func batches(_ paragraphs: [Paragraph], maxParagraphs: Int, maxCharacters: Int) -> [[Paragraph]] {
        var out: [[Paragraph]] = []
        var current: [Paragraph] = []
        var chars = 0
        for p in paragraphs {
            let size = p.text.count
            if !current.isEmpty, current.count >= maxParagraphs || chars + size > maxCharacters {
                out.append(current)
                current = []
                chars = 0
            }
            current.append(p)
            chars += size
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}
