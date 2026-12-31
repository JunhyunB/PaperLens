import AppKit
import PDFKit

/// Indices and exponents that only the PDF shows. In its text they are letters like all others ("st is a matrix"), and a paragraph with no
/// other sign of a formula would be translated with them, unrepaired. The PDF sets them smaller than the letter they stand at.
enum LayoutIndices {
    /// The paragraphs that have one, except those whose text shows it.
    static func paragraphs(_ paragraphs: [Paragraph], layout: LayoutModel, document: PDFDocument) -> [String] {
        let blocks = Dictionary(uniqueKeysWithValues: layout.blocks.map { ($0.id, $0) })
        let places = Dictionary(uniqueKeysWithValues: layout.units.map { ($0.paragraphID, $0.blockIDs) })
        return paragraphs.filter { paragraph in
            guard paragraph.text.contains(" "), !MathRestorer.showsMath(paragraph.text) else { return false }
            return (places[paragraph.id] ?? []).compactMap { blocks[$0] }.contains { block in
                guard let page = document.page(at: block.page) else { return false }
                return block.lines.contains { line in
                    guard line.location >= 0, let text = page.selection(for: NSRange(location: line.location, length: line.length))?.attributedString else { return false }
                    return hasIndex(text)
                }
            }
        }.map(\.id)
    }

    static func hasIndex(_ text: NSAttributedString) -> Bool {
        let string = text.string as NSString
        var found = false, before: CGFloat = 0
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            guard let size = (value as? NSFont)?.pointSize else { return }
            // Small capitals are 80% of the size, an index is 70 to 75%.
            if size <= 0.76 * before, isIndex(string.substring(with: range), after: string.substring(to: range.location)) { found = true; stop.pointee = true }
            before = size
        }
        return found
    }

    /// Small letters that belong to the sign before them, rather than a footnote's number or the letters of "1st".
    static func isIndex(_ small: String, after text: String) -> Bool {
        guard let first = small.first, !first.isWhitespace else { return false }
        let letters = text.reversed().prefix { $0.isLetter }.count, rest = text.dropLast(letters)
        if letters == 1 { return rest.last?.isLetter != true }
        if letters == 2 { return text.dropLast().last?.isUppercase == true && (first.isNumber || "+−-".contains(first)) }   // Ca2+, CO2
        guard letters == 0 else { return false }
        if first.isNumber || first == "−" || first == "-" { if rest.hasSuffix("10"), rest.dropLast(2).last?.isNumber != true { return true } }   // 10^6
        // f(x) with an exponent; not a footnote behind words in brackets.
        guard let close = rest.last, let open = [")": "(", "]": "["][String(close)], let start = rest.lastIndex(of: Character(open)) else { return false }
        guard first.isLetter || first.isNumber || first == "−" else { return false }
        return !rest[start...].contains(where: { $0.isWhitespace }) && rest[..<start].last?.isLetter == true && !rest[start...].dropFirst().dropLast().allSatisfy(\.isNumber)
    }
}
