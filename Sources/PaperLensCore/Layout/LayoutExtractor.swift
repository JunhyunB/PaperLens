import Foundation
import PDFKit
import AppKit

/// Layout-preserving import: groups the PDF's text lines into blocks by geometry alone (gaps,
/// indents, columns, font changes), decides which blocks carry translatable prose, and chains
/// paragraph fragments that continue across columns or pages into translation units.
/// Nothing is restructured: headings, lists and references keep their place and look.
public enum LayoutExtractor {
    public static let version = "layout-1"

    public enum LayoutImportError: Error, LocalizedError {
        case unreadable(String)
        case noText

        public var errorDescription: String? {
            switch self {
            case .unreadable(let p): return L("Couldn't open the PDF: \(p)")
            case .noText: return L("This PDF has no text layer (scans are not supported)")
            }
        }
    }

    // MARK: - Import

    /// Builds layout.json + translation.json for a PDF (copied into the directory as paper.pdf). What an earlier reading left there
    /// stays with every paragraph whose text did not change (`LayoutReread`).
    public static func importPaper(pdfURL: URL, into directory: URL) throws -> (PaperDocument, LayoutModel) {
        guard let document = PDFDocument(url: pdfURL) else { throw LayoutImportError.unreadable(pdfURL.path) }
        let data = try Data(contentsOf: pdfURL)
        let hash = Hashing.sha256(data)
        let layout = extract(document: document)
        guard layout.units.contains(where: { !$0.blockIDs.isEmpty }) else { throw LayoutImportError.noText }
        let target = directory.appendingPathComponent("paper.pdf"), existing = try? PaperDocument.load(from: directory)
        // The copy in the directory read again: the paper keeps the name of the file it came from.
        let source = target.standardizedFileURL == pdfURL.standardizedFileURL ? existing.flatMap { URL(string: $0.paper.meta.sourceURL ?? "") } ?? pdfURL : pdfURL
        var paper = buildPaper(layout: layout, document: document, id: "pdfl-" + String(hash.prefix(12)), sourceURL: source)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if target != pdfURL { try data.write(to: target, options: .atomic) }
        paper.meta.pdfPath = "paper.pdf"
        paper.meta.layoutPath = LayoutModel.fileName
        let doc = existing.map { LayoutReread.keep($0, try? LayoutModel.load(from: directory), in: paper, layout) } ?? PaperDocument(paper: paper)
        try layout.save(to: directory)
        try doc.save(to: directory)
        return (doc, layout)
    }

    // MARK: - Lines

    struct RawLine {
        var rect: CGRect
        var text: String
        var location: Int
        var length: Int
        var fontSize: CGFloat
        var bold: Bool
        var tabular: Bool
        var vertical: Bool
        /// Words of running text in it.
        var words = 0
        /// Part of a display equation.
        var equation = false
        /// Part of an algorithm box.
        var part: LayoutAlgorithms.Part?
        /// About where its letters stand. The box is taller where a large sign or a root is in the line.
        var core: CGRect {
            let height = min(rect.height, 1.2 * fontSize)
            return CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        }
    }

    /// Text lines of a page in content-stream order (PDFKit's order, which follows columns).
    static func lines(of page: PDFPage) -> [RawLine] {
        guard let all = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)) else { return [] }
        let box = page.bounds(for: .mediaBox)
        let pageText = (page.string ?? "") as NSString
        var cursor = 0
        var out: [RawLine] = []
        for sel in all.selectionsByLine() {
            let b = sel.bounds(for: page)
            guard b.width > 1, b.height > 1, let raw = sel.string else { continue }
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            var location = -1, length = 0
            if cursor < pageText.length {
                let r = pageText.range(of: text, options: [], range: NSRange(location: cursor, length: pageText.length - cursor))
                if r.location != NSNotFound { location = r.location; length = r.length; cursor = r.location + r.length }
            }
            var (size, bold) = fontInfo(of: sel, fallbackHeight: b.height)
            let vertical = b.height > 3 * size && b.width < 2.5 * size
            var rect = b
            var tabular = false
            var words = proseWords(of: sel, size: size)
            if !vertical, b.width > 0.08 * box.width, location >= 0, text.contains(" ") {
                // Words separated by big gaps: a table row, or a body line with a margin line number
                // (review drafts). Drop margin numbers; what is left decides.
                var segments = wordSegments(page: page, start: location, text: text, gap: max(14, 1.3 * size))
                if segments.count >= 2 {
                    func isMarginNumber(_ seg: Segment) -> Bool {
                        seg.text.count <= 4 && seg.text.allSatisfy(\.isNumber) && seg.rect.width < 3 * size
                    }
                    if let first = segments.first, isMarginNumber(first), segments.count >= 2 { segments.removeFirst() }
                    if let last = segments.last, isMarginNumber(last), segments.count >= 2 { segments.removeLast() }
                    let equationNumber = segments.count == 2 && equationTag.firstMatch(in: segments[1].text, range: NSRange(segments[1].text.startIndex..., in: segments[1].text)) != nil
                    if let first = segments.first, let last = segments.last {
                        text = segments.map(\.text).joined(separator: " ")
                        rect = segments.dropFirst().reduce(first.rect) { $0.union($1.rect) }
                        location = first.range.location
                        length = last.range.location + last.range.length - location
                        if let kept = page.selection(for: NSRange(location: location, length: length)) {
                            (size, bold) = fontInfo(of: kept, fallbackHeight: rect.height)
                            words = proseWords(of: kept, size: size)
                        }
                    }
                    tabular = segments.count >= 2 && !equationNumber && PDFFigureExtractor.captionInfo(text) == nil
                }
            }
            out.append(RawLine(rect: rect, text: TextNormalizer.collapseWhitespace(text), location: location, length: length,
                               fontSize: size, bold: bold, tabular: tabular, vertical: vertical, words: words))
        }
        return out
    }

    static let equationTag = try! NSRegularExpression(pattern: "^\\(\\d{1,3}[a-z]?\\)$")

    /// Some fonts do not say how tall they are. PDFKit then gives a line the height of its small letters only.
    static func full(_ line: CGRect, fontSize: CGFloat) -> CGRect {
        line.height < 0.6 * fontSize ? CGRect(x: line.minX, y: line.minY - 0.2 * fontSize, width: line.width, height: 0.9 * fontSize) : line
    }

    /// PDFKit takes wide spaces that stand over each other for the white between two columns, and reads "Figure 2:", then the second
    /// line of that caption, then the rest of the first. Pieces no more than a space apart are one line again. After "Figure 2:" the
    /// space may be wider.
    static func inRows(_ lines: [RawLine]) -> [RawLine] {
        func isSameRow(_ a: RawLine, _ b: RawLine) -> Bool { abs(a.rect.midY - b.rect.midY) < 0.7 * max(a.fontSize, b.fontSize) }
        func goesOn(_ a: RawLine, _ b: RawLine) -> Bool {
            guard !a.tabular, !b.tabular, !a.vertical, !b.vertical, abs(a.fontSize - b.fontSize) <= 0.9, abs(a.rect.midY - b.rect.midY) < 0.35 * a.fontSize else { return false }
            let gap = b.rect.minX - a.rect.maxX, isLabel = a.text.split(separator: " ").count == 2 && PDFFigureExtractor.captionInfo(a.text + " " + b.text + " x") != nil
            return gap > -1 && gap < (isLabel ? 1.2 : 0.42) * a.fontSize && realWords(a.text) + realWords(b.text) > 0
        }
        var rest = lines, out: [RawLine] = []
        while !rest.isEmpty {
            out.append(rest.removeFirst())
            while let last = out.last, let next = rest.first, !isSameRow(last, next), let i = rest.firstIndex(where: { goesOn(last, $0) }) { out.append(rest.remove(at: i)) }
        }
        return out
    }

    struct Segment {
        var text: String
        var rect: CGRect
        var range: NSRange
    }

    /// Words of a line grouped into segments; a new segment starts after a horizontal gap over `gap`. In a large heading
    /// the space after the number ("A  Proofs") is wider than 14pt already.
    static func wordSegments(page: PDFPage, start: Int, text: String, gap: CGFloat = 14) -> [Segment] {
        var segments: [Segment] = []
        var offset = 0
        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
            let length = word.utf16.count
            defer { offset += length + 1 }
            guard length > 0, let sel = page.selection(for: NSRange(location: start + offset, length: length)) else { continue }
            let wb = sel.bounds(for: page)
            guard wb.width > 0 else { continue }
            let range = NSRange(location: start + offset, length: length)
            if var last = segments.last, wb.minX - last.rect.maxX <= gap {
                last.text += " " + word
                last.rect = last.rect.union(wb)
                last.range = NSRange(location: last.range.location, length: range.location + range.length - last.range.location)
                segments[segments.count - 1] = last
            } else {
                segments.append(Segment(text: String(word), rect: wb, range: range))
            }
        }
        return segments
    }

    /// Dominant font size (by character count) and whether most of the line is bold.
    static func fontInfo(of selection: PDFSelection, fallbackHeight: CGFloat) -> (CGFloat, Bool) {
        guard let attributed = selection.attributedString, attributed.length > 0 else { return (fallbackHeight / 1.2, false) }
        var sizes: [CGFloat: Int] = [:]
        var boldCount = 0
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            sizes[(font.pointSize * 2).rounded() / 2, default: 0] += range.length
            let name = font.fontName.lowercased()
            if name.contains("bold") || name.contains("black") || name.contains("heavy") || name.contains("demi")
                || name.contains("-medi") || name.hasSuffix("medium") && !name.contains("helvetica") {
                boldCount += range.length
            }
        }
        // As many letters of one size as of another: the larger one, and the same one every time.
        guard let best = sizes.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { return (fallbackHeight / 1.2, false) }
        return (best.key, boldCount * 2 > attributed.length)
    }

    // MARK: - Display equations

    static let shortWords: Set<String> = ["am", "an", "as", "at", "be", "by", "do", "he", "in", "is", "it", "no", "of", "on", "or", "so", "to", "up", "us", "we"]
    /// Words that are at home in an equation.
    static let functionNames: Set<String> = ["arg", "argmax", "argmin", "cos", "cosh", "cov", "det", "diag", "dim", "else", "exp", "if", "inf", "ker", "lim", "liminf", "limsup",
                                             "log", "max", "min", "mod", "otherwise", "rank", "relu", "sgn", "sigmoid", "sign", "sin", "sinh", "softmax", "sup", "tan", "tanh",
                                             "trace", "var"]

    /// Words of running text. The letters of a formula are none: an index reads as part of a word ("WQxt"), but it is smaller.
    static func proseWords(of selection: PDFSelection, size: CGFloat) -> Int {
        guard let attributed = selection.attributedString else { return 0 }
        var small = IndexSet()
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            if let font = value as? NSFont, font.pointSize < 0.85 * size { small.insert(integersIn: range.location..<(range.location + range.length)) }
        }
        return proseWords(attributed.string, small: small)
    }

    static func proseWords(_ text: String, small: IndexSet = []) -> Int {
        var words = 0, offset = 0
        for token in text.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace) {
            let range = offset..<(offset + token.utf16.count)
            offset = range.upperBound + 1
            let word = token.trimmingCharacters(in: .punctuationCharacters)
            guard !range.isEmpty, !small.intersects(integersIn: range), word.allSatisfy({ $0.isLetter && $0.isCased || "-–'’".contains($0) }) else { continue }
            let lower = word.lowercased()
            // One capital at most, and that at the start or after a hyphen: not "KQV" or "WQx".
            if word.count == 2 ? shortWords.contains(lower)
                : word.count > 2 && word.dropFirst().filter(\.isUppercase).count <= word.filter({ "-–".contains($0) }).count && !functionNames.contains(lower) { words += 1 }
        }
        return words
    }

    static let equationNumber = try! NSRegularExpression(pattern: "(^|\\s)\\(([A-Z]\\.?)?\\d{1,3}(\\.\\d{1,3})?[a-z]?\\)$")
    static let relations = CharacterSet(charactersIn: "=≠≈≃≅≡≜≔≤≥≪≫∝∼∈∉⊂⊆→←↦⇒⇔∑∏∫∇∂√∞⊗⊙⊕")

    /// Marks the lines of display equations; they stay as they are in the translation. In the content stream they follow the text
    /// above like one more line of it, an equation number comes after all lines of its equation, and a fraction or a sum falls into
    /// many pieces. Their place tells: a number at the right edge, or white on both sides, and next to no words.
    static func markEquations(_ lines: inout [RawLine], columns: [CGRect]) {
        // Figures side by side make two columns of a page that has one: most of its text runs over both.
        let area = columns.dropFirst().reduce(columns.first ?? .zero) { $0.union($1) }
        let prose = lines.filter { $0.words >= 4 && !$0.vertical }
        for column in prose.filter({ $0.rect.width > 0.55 * area.width }).count * 2 > prose.count ? [area] : columns {
            let here = lines.indices.filter {
                let r = lines[$0].rect
                return !lines[$0].vertical && r.width <= column.width + 8 && r.midX >= column.minX - 4 && r.midX <= column.maxX + 4
            }
            // Small words under a brace belong to the equation.
            let sizes = Dictionary(grouping: here.filter { lines[$0].words >= 4 }, by: { lines[$0].fontSize })
            let small = 0.85 * (sizes.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.key ?? 0)
            func words(_ items: [Int]) -> Int { items.reduce(0) { $0 + (lines[$1].fontSize < small ? 0 : lines[$1].words) } }
            let texts = here.filter { words([$0]) >= 4 && !lines[$0].tabular }
            let wide = texts.filter { lines[$0].rect.width > 0.5 * column.width }
            let columnLeft = wide.map { lines[$0].rect.minX }.min() ?? column.minX, columnRight = wide.map { lines[$0].rect.maxX }.max() ?? column.maxX
            /// The text around a place: a box or a list has its own edges.
            func near(_ r: CGRect) -> [CGRect] {
                let above = wide.filter { lines[$0].rect.midY > r.maxY }.sorted { lines[$0].rect.midY < lines[$1].rect.midY }
                let below = wide.filter { lines[$0].rect.midY < r.minY }.sorted { lines[$0].rect.midY > lines[$1].rect.midY }
                return (above.prefix(3) + below.prefix(3)).map { lines[$0].rect }.filter { $0.minY - r.maxY < 60 && r.minY - $0.maxY < 60 }
            }
            func left(of r: CGRect) -> CGFloat { near(r).map(\.minX).min() ?? columnLeft }
            func right(of r: CGRect) -> CGFloat { near(r).map(\.maxX).max() ?? columnRight }
            func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat { min(a.maxY, b.maxY) - max(a.minY, b.minY) }
            func isNumbered(_ i: Int) -> Bool {
                let l = lines[i]
                return equationNumber.firstMatch(in: l.text, range: NSRange(l.text.startIndex..., in: l.text)) != nil
                    && (near(l.rect).map(\.maxX) + [columnRight]).contains { abs($0 - l.rect.maxX) < 6 }
            }

            func isRelated(_ i: Int) -> Bool { lines[i].text.rangeOfCharacter(from: relations) != nil }
            /// In one row with a line of text.
            func isBeside(_ i: Int, _ text: Int) -> Bool {
                let a = lines[i].core, b = lines[text].core
                return overlap(a, b) > 0.4 * min(a.height, b.height)
            }
            /// The short last line of a paragraph; a tall equation below reaches up to it.
            func isLastLine(_ i: Int) -> Bool {
                (isRelated(i) ? 3 : 2) <= lines[i].words && lines[i].rect.minX < left(of: lines[i].rect) + 8
            }

            // A row with a number at its end, unless it starts as text does.
            var found = Set<Int>()
            for i in here where isNumbered(i) {
                var row = here.filter { $0 == i || overlap(lines[$0].rect, lines[i].rect) > 0.4 * min(lines[$0].rect.height, lines[i].rect.height) }
                let left = left(of: lines[i].rect)
                if row.count == 1, lines[i].rect.width < 3 * lines[i].fontSize {   // halfway between two lines of one equation
                    row += here.filter { $0 != i && overlap(lines[$0].rect, lines[i].rect) > -0.6 * lines[i].fontSize && isRelated($0) && lines[$0].rect.minX > left + 12 }
                    if row.count == 1 { continue }
                }
                let text = row.filter { words([$0]) >= 4 && (lines[$0].rect.minX < left + 8 || !isRelated($0)) }
                // The number belongs to the text when that goes on up to it: "as in equation (7)".
                if text.contains(where: { isBeside(i, $0) && lines[$0].rect.maxX > lines[i].rect.minX - 3 * lines[i].fontSize }) { continue }
                found.formUnion(row.filter { !isLastLine($0) && !text.contains($0) })
            }

            // The rest, in rows of pieces that overlap. What stands beside text is a formula in the text.
            let text = here.filter { !found.contains($0) && !lines[$0].tabular && (words([$0]) >= 4 || isLastLine($0)) }
            var rows: [(rect: CGRect, items: [Int])] = []
            for i in here where found.contains(i) || !text.contains(i) && (!lines[i].tabular || words([i]) <= 1 && isRelated(i)) {
                let r = lines[i].rect
                let small = r.width < 6 * lines[i].fontSize   // the limit of a sum in the text, above or below its line
                if !found.contains(i), text.contains(where: { small ? overlap(lines[$0].rect, r) > 0.4 * r.height : isBeside(i, $0) }) { continue }
                var row = (rect: r, items: [i])
                rows.removeAll { other in
                    guard overlap(other.rect, row.rect) > 1 else { return false }
                    row = (row.rect.union(other.rect), row.items + other.items)
                    return true
                }
                rows.append(row)
            }
            var equations: [CGRect] = []
            for row in rows {
                if !row.items.contains(where: found.contains) {
                    let l = left(of: row.rect), r = right(of: row.rect), words = words(row.items)
                    let white = min(row.rect.minX - l, r - row.rect.maxX), off = abs(row.rect.midX - (l + r) / 2) / (r - l)
                    guard white > 18 && (words <= 1 || words <= 3 && off < 0.04) || white > 4 && words <= 1 && off < 0.02,
                          row.items.contains(where: isRelated),
                          !row.items.contains(where: { PDFFigureExtractor.captionInfo(lines[$0].text) != nil }),
                          // The last line of an indented paragraph.
                          !text.contains(where: { abs(lines[$0].rect.minX - row.rect.minX) < 3 && (-3..<lines[$0].fontSize).contains(lines[$0].core.minY - row.rect.maxY) }) else { continue }
                }
                found.formUnion(row.items)
                equations.append(row.rect)
            }
            // Further lines of an equation: "+ ...", a denominator, "subject to".
            var grew = true
            while grew {
                grew = false
                for row in rows where !row.items.contains(where: found.contains) && words(row.items) <= 2 {
                    let size = found.map { lines[$0].fontSize }.max() ?? 10
                    guard row.rect.minX > left(of: row.rect) + 12 || words(row.items) == 0 && row.items.contains(where: isRelated),
                          equations.contains(where: { $0.minY - row.rect.maxY < 0.9 * size && row.rect.minY - $0.maxY < 0.9 * size && $0.minX < row.rect.maxX && row.rect.minX < $0.maxX }) else { continue }
                    found.formUnion(row.items)
                    equations.append(row.rect)
                    grew = true
                }
            }
            for i in found { lines[i].equation = true }
        }
    }

    // MARK: - Blocks

    /// Groups the lines of one page into blocks. Lines arrive in reading order; a block ends at a
    /// vertical gap, a column change, an indent (new paragraph), a font change, a table row, or an equation.
    /// `isPrinted`: whether anything stands in a place of the page, words or not.
    static func blocks(from allLines: [RawLine], page: Int, box: CGRect, columns: [CGRect], nextID: inout Int, isPrinted: (CGRect) -> Bool = { _ in false }) -> [LayoutBlock] {
        var groups: [[RawLine]] = []
        var current: [RawLine] = []
        // Margin line numbers (review drafts) sit between text lines in the content stream; keep
        // them out of the grouping so they do not cut paragraphs in two.
        let textArea = columns.dropFirst().reduce(columns.first ?? box) { $0.union($1) }
        var lines: [RawLine] = []
        for l in allLines {
            let marginNumber = l.text.count <= 4 && l.text.allSatisfy(\.isNumber) && l.rect.width < 3 * l.fontSize
                && (l.rect.minX > box.minX + 0.88 * box.width || l.rect.maxX < box.minX + 0.12 * box.width)
            if marginNumber { groups.append([l]) } else { lines.append(l) }
        }

        /// Where the last row of `current` begins.
        var rowAt = 0
        func flush() {
            if !current.isEmpty { groups.append(current) }
            current = []
            rowAt = 0
        }

        for line in lines {
            guard let prev = current.last else { current.append(line); continue }
            if startsCaption(line, after: prev) { flush(); current.append(line); continue }
            var breakHere = false
            let fs = min(prev.fontSize, line.fontSize)
            // A row with a formula in it comes in pieces. Text after it stands below the row, not below the last piece.
            let pieces = line.words >= 2 ? current[rowAt...] : current.suffix(1)
            let above = pieces.filter { $0.rect.height < 1.5 * $0.fontSize }.max { $0.rect.width < $1.rect.width } ?? prev
            let gap = above.rect.minY - line.rect.maxY
            let xOverlap = pieces.contains { line.rect.minX < $0.rect.maxX - 1 && line.rect.maxX > $0.rect.minX + 1 }
            // A fragment on the same row (sub/superscript runs, a run-in heading's continuation). After a small piece that sits
            // higher or lower (a limit of a sum) the row counts, not that piece.
            let row = prev.fontSize < 0.85 * line.fontSize ? rows(of: current).last ?? prev.rect : prev.rect
            // The caption of a figure that text flows around, and the text beside it.
            let columns = prev.words >= 4 && line.words >= 4 && line.rect.minX - row.maxX > 0.75 * fs
            let sameRow = !line.vertical && !prev.vertical && !line.tabular && !prev.tabular && line.equation == prev.equation && line.part == prev.part && !columns
                && line.rect.midY >= row.minY - 1 && line.rect.midY <= row.maxY + 1
                && (line.rect.minX < row.maxX - 1 && line.rect.maxX > row.minX + 1 || (line.rect.minX >= row.maxX - 2 && line.rect.minX - row.maxX < 1.2 * fs))
            let sameTitle = line.part?.isTitle == true && line.part == prev.part
            if sameRow || sameTitle { current.append(line); continue }
            if line.vertical || prev.vertical { breakHere = true }
            else if prev.tabular != line.tabular || prev.equation != line.equation || prev.part != line.part { breakHere = true }
            else if gap > max(3, 0.55 * fs) { breakHere = true }                       // blank space above
            else if gap < -0.6 * fs { breakHere = true }                                // not below: new column/flow
            else if !xOverlap { breakHere = true }
            else if abs((pieces.map(\.fontSize).max() ?? prev.fontSize) - line.fontSize) > 0.9 { breakHere = true }
            else if above.bold != line.bold { breakHere = true }
            else {
                let sameCenter = abs(prev.rect.midX - line.rect.midX) < 2.5
                let rowMinX = rowStart(of: current)
                let indent = line.rect.minX - rowMinX
                if indent > 6, indent < 60, !sameCenter { breakHere = true }           // first-line indent of a new paragraph
                if rows(of: current).count >= 2 {
                    let bodyMinX = current.dropFirst().map(\.rect.minX).min() ?? rowMinX
                    if line.rect.minX < bodyMinX - 6, !sameCenter { breakHere = true } // outdent: list/other block
                }
            }
            if breakHere { flush() }
            rowAt = current.count
            current.append(line)
        }
        flush()

        var out: [LayoutBlock] = []
        for (group, piece) in joined(groups).flatMap({ flowing($0, isPrinted) }) {
            let rect = group.dropFirst().reduce(group[0].rect) { $0.union($1.rect) }
            var weights: [CGFloat: Int] = [:]
            for l in group { weights[l.fontSize, default: 0] += l.text.count }
            let fontSize = weights.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? group[0].fontSize
            let rowList = rows(of: group)
            let pitch: CGFloat = rowList.count >= 2
                ? (rowList.first!.midY - rowList.last!.midY) / CGFloat(rowList.count - 1)
                : fontSize * 1.2
            let column = rect.width > 0.6 * textArea.width ? textArea
                : (columns.first { $0.minX - 4 <= rect.midX && rect.midX <= $0.maxX + 4 } ?? box)
            let eachCentered = rowList.allSatisfy { abs($0.midX - rect.midX) < 2.5 }
            let narrower = rect.width < column.width - 10
            let centered = eachCentered && narrower && abs(rect.midX - column.midX) < 3
            let bold = group.allSatisfy(\.bold)
            let text = PDFImporter.joinLines(group.map(\.text))
            let layoutLines = group.map {
                LayoutLine(rect: $0.rect, text: $0.text, location: $0.location, length: $0.length, fontSize: Double($0.fontSize), bold: $0.bold)
            }
            nextID += 1
            out.append(LayoutBlock(id: "b\(nextID)", page: page, rect: rect, lines: layoutLines, role: .body, translate: true,
                                   fontSize: Double(fontSize), linePitch: Double(max(pitch, fontSize * 1.05)),
                                   centered: centered, bold: bold, text: text))
            if group.allSatisfy(\.tabular) { out[out.count - 1].role = .table; out[out.count - 1].translate = false }
            if group.allSatisfy(\.vertical) { out[out.count - 1].role = .meta; out[out.count - 1].translate = false }
            if let piece { out[out.count - 1].flow = piece == 0 ? out[out.count - 1].id : out[out.count - 2].flow }
            if let part = group[0].part, group.allSatisfy({ $0.part == part }) { out[out.count - 1].role = part.isTitle ? .caption : .math; out[out.count - 1].translate = part.isTitle }
            else if group.allSatisfy(\.equation) { out[out.count - 1].role = .math; out[out.count - 1].translate = false }
        }
        // The box of a paragraph can be so tall that the equation next to it stands inside. It ends at the equation.
        let equations = out.filter { $0.role == .math }.map(\.rect)
        for i in out.indices where out[i].translate {
            for e in equations where out[i].rect.intersects(e) && e.midY > out[i].rect.minY && e.midY < out[i].rect.maxY {
                let r = out[i].rect, isBelow = e.midY < r.midY
                let rest = isBelow ? CGRect(x: r.minX, y: e.maxY, width: r.width, height: r.maxY - e.maxY) : CGRect(x: r.minX, y: r.minY, width: r.width, height: e.minY - r.minY)
                if rest.height > 0.9 * CGFloat(out[i].fontSize), out[i].lines.allSatisfy({ $0.rect.midY > rest.minY && $0.rect.midY < rest.maxY }) { out[i].rect = rest }
            }
        }
        return out
    }

    /// A fraction or a sum in the text can still cut a paragraph in two. The pieces then lie over each other, and so would their
    /// translations: they are one paragraph, together with what is left of the formula between them.
    static func joined(_ groups: [[RawLine]]) -> [[RawLine]] {
        func rect(_ g: [RawLine]) -> CGRect { g.dropFirst().reduce(g[0].rect) { $0.union($1.rect) } }
        func size(_ g: [RawLine]) -> CGFloat { g.max { $0.text.count < $1.text.count }?.fontSize ?? 10 }
        func words(_ g: [RawLine]) -> Int { g.reduce(0) { $0 + $1.words } }
        func isText(_ g: [RawLine]) -> Bool { !g.contains { $0.tabular || $0.equation || $0.vertical || $0.part != nil } }
        func areOne(_ a: [RawLine], _ b: [RawLine]) -> Bool {
            guard isText(a), isText(b), words(a) > 0, words(b) > 0, words(a) + words(b) >= 8, abs(size(a) - size(b)) <= 0.9, a.allSatisfy(\.bold) == b.allSatisfy(\.bold) else { return false }
            let r = rect(a), q = rect(b), both = r.intersection(q)
            return !both.isNull && both.height > 0.4 * size(b) && both.width > 0.5 * min(r.width, q.width)
        }
        var out: [[RawLine]] = [], i = 0
        while i < groups.count {
            var group = groups[i], next = i + 1
            while let k = (next..<min(next + 4, groups.count)).first(where: { areOne(group, groups[$0]) }) {
                let whole = rect(group).union(rect(groups[k])), between = groups[next..<k]
                guard between.allSatisfy({ g in isText(g) && words(g) == 0 && whole.contains(CGPoint(x: rect(g).midX, y: rect(g).midY)) }) else { break }
                group += between.flatMap { $0 } + groups[k]
                next = k + 1
            }
            out.append(group)
            i = next
        }
        return out
    }

    /// A caption below the words of its figure, "(a) ..." or the name of an axis. The line of a paragraph can begin with "Figure 2." as
    /// well, but the one before it is as long.
    static func startsCaption(_ line: RawLine, after previous: RawLine) -> Bool {
        PDFFigureExtractor.captionInfo(line.text) != nil && previous.rect.width < 0.5 * line.rect.width
    }

    /// Rows of a group: lines whose vertical centres coincide are one row (fragments).
    static func rows(of lines: [RawLine]) -> [CGRect] { rows(of: lines.map(\.rect)) }

    static func rows(of rects: [CGRect]) -> [CGRect] {
        var rows: [CGRect] = []
        for r in rects {
            if let last = rows.last, r.midY >= last.minY - 1, r.midY <= last.maxY + 1 {
                rows[rows.count - 1] = last.union(r)
            } else {
                rows.append(r)
            }
        }
        return rows
    }

    /// Left edge of the last row of a group.
    static func rowStart(of lines: [RawLine]) -> CGFloat {
        rows(of: lines).last?.minX ?? lines.last!.rect.minX
    }

    /// Text that flows around a small figure, a table or an algorithm has short lines beside it and long ones above or below. One box
    /// around all of them would lie over it, and the translation would paint it over: the short lines get a box of their own.
    static func flowing(_ group: [RawLine], _ isPrinted: (CGRect) -> Bool) -> [(lines: [RawLine], piece: Int?)] {
        guard !group.contains(where: { $0.tabular || $0.equation || $0.vertical || $0.part != nil }) else { return [(group, nil)] }
        var rows: [(rect: CGRect, lines: [RawLine])] = []
        for line in group {
            if let last = rows.last, line.rect.midY >= last.rect.minY - 1, line.rect.midY <= last.rect.maxY + 1 {
                rows[rows.count - 1] = (last.rect.union(line.rect), last.lines + [line])
            } else {
                rows.append((line.rect, [line]))
            }
        }
        guard rows.count >= 3 else { return [(group, nil)] }
        // Rows of the same width. The first of a paragraph can be indented, the last one short.
        var runs: [(rect: CGRect, lines: [RawLine], count: Int)] = []
        for (i, row) in rows.enumerated() {
            if let run = runs.last, abs(row.rect.minX - run.rect.minX) < (i == 1 ? 40 : 6),
               abs(row.rect.maxX - run.rect.maxX) < 6 || i == rows.count - 1 && row.rect.maxX < run.rect.maxX {
                runs[runs.count - 1] = (run.rect.union(row.rect), run.lines + row.lines, run.count + 1)
            } else {
                runs.append((row.rect, row.lines, 1))
            }
        }
        // The labels of a table and the entries of a list end where they end: that is no text that flows around something.
        guard group.reduce(0, { $0 + $1.words }) >= 3 * rows.count, 4 * runs.filter({ $0.count > 1 }).reduce(0, { $0 + $1.count }) >= 3 * rows.count else { return [(group, nil)] }
        let left = rows.map(\.rect.minX).min()!, right = rows.map(\.rect.maxX).max()!
        var pieces: [[RawLine]] = [], wasBeside = true
        for run in runs {
            let r = run.rect, beside = run.count >= 2 && (right - r.maxX > 40 && isPrinted(CGRect(x: r.maxX + 3, y: r.minY, width: right - r.maxX - 3, height: r.height))
                || r.minX - left > 40 && isPrinted(CGRect(x: left, y: r.minY, width: r.minX - left - 3, height: r.height)))
            if beside || wasBeside { pieces.append(run.lines) } else { pieces[pieces.count - 1] += run.lines }
            wasBeside = beside
        }
        return pieces.count == 1 ? [(group, nil)] : pieces.enumerated().map { ($0.element, $0.offset) }
    }

    /// Column x-ranges of a page: the full text area, or its two halves when lines cluster in both.
    static func columns(for lines: [RawLine], box: CGRect) -> [CGRect] {
        let wide = lines.filter { !$0.vertical && $0.rect.width > 0.25 * box.width }
        guard let first = wide.first else { return [box] }
        let area = wide.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        let narrow = wide.filter { $0.rect.width < 0.55 * area.width }
        let left = narrow.filter { $0.rect.midX < area.midX }.count
        let right = narrow.filter { $0.rect.midX >= area.midX }.count
        if left >= 3, right >= 3 {
            let half = area.width / 2
            return [CGRect(x: area.minX, y: area.minY, width: half, height: area.height),
                    CGRect(x: area.midX, y: area.minY, width: half, height: area.height)]
        }
        return [area]
    }

    // MARK: - Classification

    static let referencesHeading = try! NSRegularExpression(pattern: "^(references|bibliography)\\s*$", options: [.caseInsensitive])
    static let referenceEntry = try! NSRegularExpression(pattern: "^(\\[\\d+\\]|\\d+\\.)\\s")
    /// Part of an entry and no heading: an address, a year with a full stop, the end of a sentence. The addresses of some papers come in
    /// larger letters than the text.
    static let referenceRest = try! NSRegularExpression(pattern: "https?:|www\\.|\\bURL\\b|/\\S*/|\\b(19|20)\\d\\d[a-z]?\\.|[.,;]$")
    /// "Appendix", "6 APPENDIX", "A PROOFS", "B.1 SETUP"; not "A. VASWANI, N. SHAZEER".
    static let appendixHeading = try! NSRegularExpression(pattern: "^(\\d+\\.?\\s+)?(?i:appendix|appendices|supplementary|supplemental)\\b|^[A-Z](\\.\\d+)*\\s+\\S|^[A-Z](\\.\\d+)*\\.\\s+[^,]+$")
    static let pageNumber = try! NSRegularExpression(pattern: "^(page\\s+)?\\d{1,4}(\\s*(of|/)\\s*\\d{1,4})?$", options: [.caseInsensitive])
    static func isPageNumber(_ text: String) -> Bool { pageNumber.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }

    /// Tokens that read as words: three or more letters, or a lowercase two-letter word ("is", "of").
    static func realWords(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).filter { tok in
            let letters = tok.filter { $0.isLetter }.count
            if letters >= 3 { return letters * 2 >= tok.count }
            if letters == 2, tok.count == 2 { return tok.allSatisfy { $0.isLowercase } }
            return tok == "a" || tok == "I" || tok == "A"
        }.count
    }

    static func letterRatio(_ text: String) -> Double {
        let chars = text.filter { !$0.isWhitespace }
        guard !chars.isEmpty else { return 0 }
        return Double(chars.filter { $0.isLetter }.count) / Double(chars.count)
    }

    /// "A PROOFS" or a bold "B.1 Setup". Small capitals (ICLR) count with their small size, so size alone does not tell.
    static func isAppendixHeading(_ b: LayoutBlock) -> Bool {
        let capitals = !b.text.contains(where: \.isLowercase) && b.text.split(separator: " ").contains { $0.filter(\.isLetter).count >= 3 }
        return (b.bold || capitals) && appendixHeading.firstMatch(in: b.text, range: NSRange(b.text.startIndex..., in: b.text)) != nil
    }

    static let sectionNumber = try! NSRegularExpression(pattern: "^(\\d+(\\.\\d+)+|[A-Z](\\.\\d+)+|(?i:appendix)\\s+[A-Z])\\.?\\s+[A-Z]")
    /// "4.2 Setup", "A.3.5 Results", "Appendix F ...", or a bold "1 Introduction".
    static func beginsSection(_ b: LayoutBlock) -> Bool {
        b.lines.count <= 2 && !b.text.hasSuffix(".") && (b.bold && PDFImporter.looksLikeHeading(b.text) || sectionNumber.firstMatch(in: b.text, range: NSRange(b.text.startIndex..., in: b.text)) != nil)
    }

    static func endsReferences(_ b: LayoutBlock, words: Int, bodyFontSize: Double) -> Bool {
        func matches(_ pattern: NSRegularExpression) -> Bool { pattern.firstMatch(in: b.text, range: NSRange(b.text.startIndex..., in: b.text)) != nil }
        guard b.lines.count <= 2, !b.text.contains("("), !b.text.lowercased().contains("et al"), !matches(referenceEntry) else { return false }
        if words <= 16, isAppendixHeading(b) { return true }
        // Half a word at the end: the first line of a heading ("C. Using a kernel den-"), or a line of an entry.
        return b.fontSize > bodyFontSize + 0.8 && words <= 10 && !matches(referenceRest) && (!b.text.hasSuffix("-") || matches(appendixHeading))
    }

    /// The line at the top of a page that comes back on other pages ("Published as a conference paper at ...").
    static func runningHeads(in blocks: [LayoutBlock], pages: [LayoutPage]) -> [Int: LayoutBlock] {
        func bare(_ s: String) -> String { s.filter { !$0.isNumber && !$0.isWhitespace } }
        let heights = Dictionary(pages.map { ($0.index, $0.height) }, uniquingKeysWith: { a, _ in a })
        // Above it there can be words of a picture that nobody sees, so it need not be the first line. It is always as high on the page.
        let tops = blocks.filter { $0.lines.count == 1 && $0.rect.minY > 0.9 * (heights[$0.page] ?? .infinity) }
        let seen = Dictionary(grouping: tops, by: { bare($0.text) }).filter { text, all in
            let height = all.map(\.rect.minY).sorted()[all.count / 2]
            return text.count > 3 && Set(all.filter { abs($0.rect.minY - height) < 3 }.map(\.page)).count >= 3
        }
        var out: [Int: LayoutBlock] = [:]
        for b in tops where seen[bare(b.text)] != nil && (out[b.page].map { $0.rect.minY < b.rect.minY } ?? true) { out[b.page] = b }
        // PDFKit sometimes gives the head of a page the bounds of a picture below it. The words tell, the place is that of the others.
        for b in blocks where b.lines.count == 1 && out[b.page] == nil && b.rect.height > 3 * b.fontSize {
            guard let other = seen[bare(b.text)]?.first else { continue }
            var head = b
            head.rect = other.rect
            out[b.page] = head
        }
        return out
    }

    /// Assigns roles and the translate flag. `bodyFontSize` is the document's dominant size.
    static let equationNumbered = try! NSRegularExpression(pattern: "\\(\\d{1,3}[a-z]?\\)\\s*$")

    static func classify(_ blocks: inout [LayoutBlock], bodyFontSize: Double, titleNorm: String? = nil) {
        var inReferences = false
        for i in blocks.indices {
            var b = blocks[i]
            defer { blocks[i] = b }
            if b.role != .body { continue }   // known already: a table row, an equation, an algorithm
            if let flow = b.flow, flow != b.id, i > 0, blocks[i - 1].flow == flow { b.role = blocks[i - 1].role; b.translate = blocks[i - 1].translate; continue }
            let text = b.text
            let lower = text.lowercased()
            let words = realWords(text)
            let tokens = text.split(separator: " ")
            let contactTokens = tokens.filter { $0.contains("@") || $0.lowercased().hasPrefix("http") || $0.lowercased().hasPrefix("www.") }.count
            let ratio = letterRatio(text)

            if referencesHeading.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                inReferences = true
                b.role = .heading; b.translate = true
                continue
            }
            if inReferences {
                // Leave the bibliography alone until a larger heading or an appendix shows up.
                if endsReferences(b, words: words, bodyFontSize: bodyFontSize) {
                    inReferences = false
                } else if PDFFigureExtractor.captionInfo(text) == nil {   // a figure or a table can stand between the entries
                    b.role = .reference; b.translate = false
                    continue
                }
            }
            if lower.hasPrefix("arxiv:") || pageNumber.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                b.role = .meta; b.translate = false; continue
            }
            if b.page > 0, let titleNorm, NormalizedText.normalizeQuery(text) == titleNorm {
                b.role = .meta; b.translate = false; continue   // running header
            }
            if !tokens.isEmpty, contactTokens * 3 >= tokens.count {
                b.role = .meta; b.translate = false; continue
            }
            if words == 0 {
                b.role = ratio < 0.5 ? .math : .meta; b.translate = false; continue
            }
            // In smaller letters than the text it is no paragraph that happens to begin with "Figure 2."
            if PDFFigureExtractor.captionInfo(text, anyLength: b.fontSize < bodyFontSize - 0.4) != nil {
                b.role = .caption; b.translate = true; continue
            }
            let singleWord = tokens.count == 1 && (text.first?.isUppercase ?? false) && text.allSatisfy { $0.isLetter || $0 == "." || $0 == ":" }
            if b.lines.count <= 3, PDFImporter.looksLikeHeading(text) || singleWord {
                b.role = .heading; b.translate = true; continue
            }
            // Display equations: few words, math residue, an equation number, not a full text line.
            let rowCount = rows(of: b.lines.map(\.rect)).count
            if words <= 6, rowCount <= 4, equationNumbered.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                b.role = .math; b.translate = false; continue
            }
            if words <= 3, rowCount <= 3, MathRestorer.looksMathy(text) || ratio < 0.6 {
                b.role = .math; b.translate = false; continue
            }
            if words <= 1, ratio < 0.7 {
                b.role = .math; b.translate = false; continue
            }
            if b.lines.count <= 2, words <= 14, b.fontSize > bodyFontSize + 0.8 || (b.bold && !text.hasSuffix(".")) {
                b.role = .heading; b.translate = true; continue
            }
            if b.fontSize < bodyFontSize - 2.5, words <= 12 {
                b.role = .figure; b.translate = false; continue   // tiny labels inside figures
            }
            b.role = .body; b.translate = true
        }
        for i in blocks.indices where blocks[i].role == .heading { blocks[i].bold = true }
        frontMatter(&blocks)
    }

    /// Text beside a caption goes on beside its figure or table (one that text flows around). What is left of the region.
    static func besideText(_ region: CGRect, caption: LayoutBlock, blocks: [LayoutBlock]) -> CGRect {
        var left = region.minX, right = region.maxX
        for b in blocks where b.page == caption.page && b.id != caption.id && [.body, .figure].contains(b.role) && realWords(b.text) >= 5
            && b.rect.minY < caption.rect.maxY && b.rect.maxY > caption.rect.minY {
            if b.rect.maxX < caption.rect.minX { left = max(left, b.rect.maxX + 4) }
            if b.rect.minX > caption.rect.maxX { right = min(right, b.rect.minX - 4) }
        }
        return right - left > 20 ? CGRect(x: left, y: region.minY, width: right - left, height: region.height) : region
    }

    /// The size most of the text has.
    static func bodyFontSize(of blocks: [LayoutBlock]) -> Double {
        var weights: [Double: Int] = [:]
        for line in blocks.flatMap(\.lines) { weights[line.fontSize, default: 0] += line.text.count }
        return weights.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 10
    }

    /// Text of the paper itself, not of a figure or a table: in its size, from the left edge of a column (lists a little further in)
    /// over most of the width. A numbered heading can be short. `notes`: footnotes, too, and the captions of parts, which are smaller.
    static func isRunningText(_ b: LayoutBlock, columns: [CGRect], bodyFontSize: Double, notes: Bool) -> Bool {
        let area = columns.dropFirst().reduce(columns.first ?? .zero) { $0.union($1) }
        guard b.role == .body || b.role == .heading, b.fontSize > bodyFontSize - 2.1,
              let column = (columns + [area]).first(where: { b.rect.minX > $0.minX - 6 && b.rect.minX < $0.minX + 40 && b.rect.maxX < $0.maxX + 6 }) else { return false }
        let words = realWords(b.text)
        if b.fontSize < bodyFontSize - 0.6 { return notes && b.rect.width > 0.9 * column.width && words >= 12 && rows(of: b.lines.map(\.rect)).count >= 2 }
        let isLarge = b.fontSize > bodyFontSize + 0.8 && appendixHeading.firstMatch(in: b.text, range: NSRange(b.text.startIndex..., in: b.text)) != nil
        if b.role == .heading || beginsSection(b) || isLarge { return PDFImporter.splitHeading(b.text).0 != nil || beginsSection(b) || isLarge }
        // "We list the most important features in Table 4." is half a line wide.
        let isSentence = b.text.hasSuffix(".") && b.text.first?.isUppercase == true && b.fontSize > bodyFontSize - 0.4 && abs(b.rect.minX - column.minX) < 3
        return (b.rect.width > 0.6 * column.width || isSentence) && words >= 8 || b.text.hasPrefix("•") && words >= 3
    }

    /// Text that lies inside a figure region (above a "Figure N" caption) or a table region
    /// (below a "Table N" caption, or above it) is part of the graphic and stays as it is. The region runs from
    /// the caption to the nearest running text in the caption's column, or to the page margin. `cellText`: blocks that hold a paragraph in a table, which is translated.
    static func markFigureText(_ blocks: inout [LayoutBlock], pageBoxes: [Int: CGRect], pageColumns: [Int: [CGRect]], bodyFontSize: Double, cellText: Set<String> = []) {
        let running = Set(blocks.filter { isRunningText($0, columns: pageColumns[$0.page] ?? [], bodyFontSize: bodyFontSize, notes: true) }.map(\.id))
        for ci in blocks.indices where blocks[ci].role == .caption {
            let caption = blocks[ci]
            guard let info = PDFFigureExtractor.captionInfo(caption.text, anyLength: true), let box = pageBoxes[caption.page] else { continue }
            let cols = pageColumns[caption.page] ?? [box]
            let textArea = cols.dropFirst().reduce(cols[0]) { $0.union($1) }
            let isWide = caption.rect.width > 0.6 * textArea.width || caption.rect.minX < textArea.midX - 20 && caption.rect.maxX > textArea.midX + 20
            let col = isWide ? textArea : (cols.first { $0.minX - 4 <= caption.rect.midX && caption.rect.midX <= $0.maxX + 4 } ?? textArea)
            // A figure can be wider than the text: it has the margins, too.
            let left = col.minX < textArea.minX + 1 ? box.minX : col.minX - 2, right = col.maxX > textArea.maxX - 1 ? box.maxX : col.maxX + 2
            let near = blocks.filter { $0.page == caption.page && $0.id != caption.id && min($0.rect.maxX, col.maxX) - max($0.rect.minX, col.minX) > 12 }
            let stops = near.filter { running.contains($0.id) }
            var region: CGRect
            switch info.0 {
            case .figure:
                let top = stops.filter { $0.rect.minY >= caption.rect.maxY - 1 }.map(\.rect.minY).min() ?? (box.maxY - 20)
                region = CGRect(x: left, y: caption.rect.maxY + 2, width: right - left, height: top - caption.rect.maxY - 4)
            case .table:
                // The rows nearer to the caption are its own.
                let rows = near.filter { $0.role == .table || cellText.contains($0.id) }.map(\.rect)
                let above = rows.filter { $0.minY >= caption.rect.maxY - 1 }.map { $0.minY - caption.rect.maxY }.min() ?? .infinity
                let below = rows.filter { $0.maxY <= caption.rect.minY + 1 }.map { caption.rect.minY - $0.maxY }.min() ?? .infinity
                if above < below, above < 40 {
                    let top = stops.filter { $0.rect.minY >= caption.rect.maxY - 1 }.map(\.rect.minY).min() ?? (box.maxY - 20)
                    region = CGRect(x: left, y: caption.rect.maxY + 2, width: right - left, height: top - caption.rect.maxY - 4)
                } else {
                    let bottom = stops.filter { $0.rect.maxY <= caption.rect.minY + 1 }.map(\.rect.maxY).max() ?? (box.minY + 20)
                    region = CGRect(x: left, y: bottom + 2, width: right - left, height: caption.rect.minY - bottom - 4)
                }
            }
            guard region.height >= 20 else { continue }
            // Beside another caption stands a figure or a table, too, and no running text.
            let paired = blocks.contains { $0.role == .caption && $0.page == caption.page && $0.id != caption.id && $0.rect.minY < caption.rect.maxY && $0.rect.maxY > caption.rect.minY }
            if !paired { region = besideText(region, caption: caption, blocks: blocks) }
            if ProcessInfo.processInfo.environment["PAPERLENS_LAYOUTDEBUG"] != nil {
                print("figure region p\(caption.page) \(caption.id) '\(caption.text.prefix(30))' kind=\(info.0) region=[\(Int(region.minX))..\(Int(region.maxX)) x \(Int(region.minY))..\(Int(region.maxY))]")
            }
            for i in blocks.indices where blocks[i].page == caption.page && blocks[i].translate && blocks[i].role != .caption && !running.contains(blocks[i].id) {
                let r = blocks[i].rect
                let core = r.insetBy(dx: r.width * 0.25, dy: r.height * 0.25)
                guard region.contains(core), blocks[i].flow == nil, !cellText.contains(blocks[i].id) else { continue }
                // Running text that merely sits inside the span keeps translating; figure text is short, tiny or narrow.
                if blocks[i].lines.count <= 4 || blocks[i].fontSize < 9 || r.width < 0.5 * min(region.width, col.width + 4) {
                    blocks[i].role = .figure
                    blocks[i].translate = false
                }
            }
        }
    }

    /// Page 1 before the abstract/first real paragraph: authors, affiliations and e-mails stay as they are.
    static func frontMatter(_ blocks: inout [LayoutBlock]) {
        guard let titleIndex = blocks.indices.first(where: { blocks[$0].page == 0 && blocks[$0].role == .heading }) else { return }
        guard let bodyIndex = blocks.indices.first(where: { $0 > titleIndex && blocks[$0].page == 0 && blocks[$0].role == .body && realWords(blocks[$0].text) >= 30 }) else { return }
        for i in (titleIndex + 1)..<bodyIndex where blocks[i].page == 0 && blocks[i].translate {
            let b = blocks[i]
            if b.role == .heading, b.text.lowercased().hasPrefix("abstract") || PDFImporter.looksLikeHeading(b.text) { continue }
            if b.role == .caption { continue }
            if b.text.contains("@") || realWords(b.text) <= 15 {
                blocks[i].role = .meta
                blocks[i].translate = false
            }
        }
    }

    // MARK: - Units

    static func endsMidSentence(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        if last == "-" { return true }
        return !".?!".contains(last)
    }

    static func startsLowercase(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return first.isLetter && first.isLowercase
    }

    /// Chains body blocks into units. A block joins the open unit when it reads as the continuation
    /// of a sentence that the previous body block left unfinished. "... as follows:" is finished by the
    /// equation after it: what leads to an equation stays in front of it.
    static func units(from blocks: [LayoutBlock]) -> [LayoutUnit] {
        var units: [(blocks: [LayoutBlock], text: String)] = []
        var open: Int? = nil
        for block in blocks where block.translate || block.role == .math {
            if block.role == .math {
                if let o = open, units[o].text.hasSuffix(":") { open = nil }
                continue
            }
            if let flow = block.flow, let o = units.indices.last, units[o].blocks.last?.flow == flow {
                units[o].blocks.append(block)
                units[o].text = PDFImporter.joinLines([units[o].text, block.text])
                open = block.role == .body && endsMidSentence(units[o].text) ? o : nil
                continue
            }
            if block.role == .body, let o = open, units[o].blocks.count < 6 {
                let prev = units[o]
                let last = prev.blocks.last!
                let sameSize = abs(last.fontSize - block.fontSize) <= 0.9
                let sideBySide = last.page == block.page && last.rect.minY < block.rect.maxY && block.rect.minY < last.rect.maxY
                    && (last.rect.maxX <= block.rect.minX + 2 || block.rect.maxX <= last.rect.minX + 2)
                let continues = startsLowercase(block.text) || (endsMidSentence(prev.text) && !(block.text.first?.isUppercase ?? false))
                if sameSize, continues, !sideBySide, !LayoutSentences.beginsItem(block.text, after: prev.text) {
                    units[o].blocks.append(block)
                    units[o].text = PDFImporter.joinLines([prev.text, block.text])
                    open = endsMidSentence(units[o].text) ? o : nil
                    continue
                }
            }
            units.append(([block], block.text))
            open = block.role == .body && endsMidSentence(block.text) ? units.count - 1 : nil
        }
        return units.enumerated().map { LayoutUnit(paragraphID: "p\($0.offset + 1)", blockIDs: $0.element.blocks.map(\.id)) }
    }

    // MARK: - Whole document

    public static func extract(document: PDFDocument) -> LayoutModel {
        var pages: [LayoutPage] = []
        var allBlocks: [LayoutBlock] = []
        var nextID = 0
        var sizeWeights: [Double: Int] = [:]
        var perPage: [(Int, [RawLine], CGRect)] = []
        var cellText: Set<String> = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let box = page.bounds(for: .mediaBox)
            pages.append(LayoutPage(index: index, width: Double(box.width), height: Double(box.height)))
            let lines = inReadingOrder(inRows(lines(of: page).map { var line = $0; line.rect = full(line.rect, fontSize: line.fontSize); return line }), box: box)
            for l in lines { sizeWeights[Double(l.fontSize), default: 0] += l.text.count }
            perPage.append((index, lines, box))
        }
        let bodyFontSize = sizeWeights.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 10
        var pageBoxes: [Int: CGRect] = [:]
        var pageColumns: [Int: [CGRect]] = [:]
        for (index, found, box) in perPage {
            let cols = columns(for: found, box: box)
            var lines = found
            markEquations(&lines, columns: cols)
            // Drawn only when needed.
            var ink: TranslatedPDFRenderer.PageInk?
            func page() -> TranslatedPDFRenderer.PageInk? {
                if ink == nil { ink = document.page(at: index).flatMap(TranslatedPDFRenderer.PageInk.init) }
                return ink
            }
            LayoutAlgorithms.mark(&lines, on: page)
            pageBoxes[index] = box
            pageColumns[index] = cols
            var ofPage = blocks(from: lines, page: index, box: box, columns: cols, nextID: &nextID) { page()?.isPrinted(in: $0) ?? false }
            cellText.formUnion(LayoutTables.mark(&ofPage, on: page))
            allBlocks.append(contentsOf: ofPage)
        }
        // Before the roles are given: a head read as text ends up in the sentence that goes on below it.
        let heads = Set(runningHeads(in: allBlocks, pages: pages).values.map(\.id))
        for i in allBlocks.indices where heads.contains(allBlocks[i].id) { allBlocks[i].role = .meta; allBlocks[i].translate = false }
        let titleNorm = PDFImporter.titleGuess(document: document).map(NormalizedText.normalizeQuery)
        classify(&allBlocks, bodyFontSize: bodyFontSize, titleNorm: titleNorm)
        markFigureText(&allBlocks, pageBoxes: pageBoxes, pageColumns: pageColumns, bodyFontSize: bodyFontSize, cellText: cellText)
        let units = units(from: allBlocks)
        let whole = LayoutSentences.joined(units, blocks: &allBlocks, columns: pageColumns)
        return LayoutModel(pages: pages, blocks: allBlocks, units: whole)
    }

    /// The Paper for a layout model: one paragraph per unit, all in a single section. The title is
    /// the unit that matches the largest-font text of page 1.
    public static func buildPaper(layout: LayoutModel, document: PDFDocument, id: String, sourceURL: URL) -> Paper {
        let splitter = SentenceSplitter()
        let byID = Dictionary(uniqueKeysWithValues: layout.blocks.map { ($0.id, $0) })
        var paragraphs: [Paragraph] = []
        for unit in layout.units {
            let blocks = unit.blockIDs.compactMap { byID[$0] }
            let text = PDFImporter.joinLines(blocks.map(\.text))
            let pieces = splitter.split(text)
            guard !pieces.isEmpty else { continue }
            let pid = unit.paragraphID
            paragraphs.append(Paragraph(id: pid, sentences: pieces.enumerated().map { Sentence(id: "\(pid)-s\($0.offset + 1)", text: $0.element) },
                                        sourceId: blocks.first.map { "page:\($0.page)" }))
        }
        let titleText = PDFImporter.titleGuess(document: document) ?? sourceURL.deletingPathExtension().lastPathComponent
        // Spaces aside: a block keeps the break of a word split in capitals ("DETEC- TION").
        func letters(_ text: String) -> String { NormalizedText.normalizeQuery(text).filter { $0 != " " } }
        let titleLetters = letters(titleText)
        var title: Paragraph
        if let i = paragraphs.firstIndex(where: { letters($0.text) == titleLetters }) {
            title = paragraphs.remove(at: i)
            if !title.text.contains(where: \.isLowercase) {   // small caps: the guess has the real case
                title.sentences = splitter.split(titleText).enumerated().map { Sentence(id: "\(title.id)-s\($0.offset + 1)", text: $0.element) }
            }
        } else {
            title = Paragraph(id: "p0", sentences: [Sentence(id: "p0-s1", text: titleText)])
        }
        let section = Section(id: "sec1", level: 1, blocks: paragraphs.map { .paragraph($0) })
        var meta = PaperMeta(extractorVersion: version, sourceURL: sourceURL.absoluteString)
        meta.layoutPath = LayoutModel.fileName
        meta.hiddenMath = LayoutIndices.paragraphs(paragraphs, layout: layout, document: document)
        return Paper(id: id, source: .pdf, arxivId: PDFImporter.detectArxivID(in: document)?.base, title: title, authors: [],
                     abstract: nil, sections: [section], inlineMath: [:], meta: meta)
    }

    // MARK: - Debug rendering

    /// Renders a page to PNG with block outlines coloured by role (body blue, heading purple,
    /// caption green, skipped grey/red) and unit ids, for checking the extraction by eye.
    public static func debugImage(document: PDFDocument, layout: LayoutModel, page index: Int, scale: CGFloat = 2) -> Data? {
        guard let page = document.page(at: index) else { return nil }
        let box = page.bounds(for: .mediaBox)
        let size = CGSize(width: box.width * scale, height: box.height * scale)
        let image = NSImage(size: size)
        image.lockFocus()
        guard let ctx = NSGraphicsContext.current?.cgContext else { image.unlockFocus(); return nil }
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(.white)
        ctx.fill(box)
        page.draw(with: .mediaBox, to: ctx)
        let unitOf = Dictionary(uniqueKeysWithValues: layout.units.flatMap { u in u.blockIDs.map { ($0, u.paragraphID) } })
        for block in layout.blocks where block.page == index {
            let color: NSColor
            switch block.role {
            case .body: color = .systemBlue
            case .heading: color = .systemPurple
            case .caption: color = .systemGreen
            case .reference: color = .systemGray
            case .table: color = .systemOrange
            case .math: color = .systemRed
            case .meta: color = .systemBrown
            case .figure: color = .systemTeal
            }
            ctx.setStrokeColor(color.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(block.translate ? 0.8 : 0.5)
            if !block.translate { ctx.setLineDash(phase: 0, lengths: [2, 2]) } else { ctx.setLineDash(phase: 0, lengths: []) }
            ctx.stroke(block.rect.insetBy(dx: -1, dy: -1))
            ctx.setLineDash(phase: 0, lengths: [])
            let label = (unitOf[block.id] ?? "") + "/" + block.id
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 4.5), .foregroundColor: color]
            let str = NSAttributedString(string: label, attributes: attrs)
            str.draw(at: CGPoint(x: block.rect.minX - 1, y: block.rect.maxY + 0.5))
        }
        ctx.restoreGState()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
