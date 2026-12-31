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

    /// Builds layout.json + translation.json for a PDF (copied into the directory as paper.pdf).
    public static func importPaper(pdfURL: URL, into directory: URL) throws -> (PaperDocument, LayoutModel) {
        guard let document = PDFDocument(url: pdfURL) else { throw LayoutImportError.unreadable(pdfURL.path) }
        let data = try Data(contentsOf: pdfURL)
        let hash = Hashing.sha256(data)
        let layout = extract(document: document)
        guard layout.units.contains(where: { !$0.blockIDs.isEmpty }) else { throw LayoutImportError.noText }
        var paper = buildPaper(layout: layout, document: document, id: "pdfl-" + String(hash.prefix(12)), sourceURL: pdfURL)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("paper.pdf")
        if target != pdfURL { try data.write(to: target, options: .atomic) }
        paper.meta.pdfPath = "paper.pdf"
        paper.meta.layoutPath = LayoutModel.fileName
        var translation = Translation()
        if let existing = try? PaperDocument.load(from: directory) { translation = existing.translation }
        let doc = PaperDocument(paper: paper, translation: translation)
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
                        }
                    }
                    tabular = segments.count >= 2 && !equationNumber && PDFFigureExtractor.captionInfo(text) == nil
                }
            }
            out.append(RawLine(rect: rect, text: TextNormalizer.collapseWhitespace(text), location: location, length: length,
                               fontSize: size, bold: bold, tabular: tabular, vertical: vertical))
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
        guard let best = sizes.max(by: { $0.value < $1.value }) else { return (fallbackHeight / 1.2, false) }
        return (best.key, boldCount * 2 > attributed.length)
    }

    // MARK: - Blocks

    /// Groups the lines of one page into blocks. Lines arrive in reading order; a block ends at a
    /// vertical gap, a column change, an indent (new paragraph), a font change, or a table row.
    static func blocks(from allLines: [RawLine], page: Int, box: CGRect, columns: [CGRect], nextID: inout Int) -> [LayoutBlock] {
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

        func flush() {
            if !current.isEmpty { groups.append(current) }
            current = []
        }

        for line in lines {
            guard let prev = current.last else { current.append(line); continue }
            if startsCaption(line, after: prev) { flush(); current.append(line); continue }
            var breakHere = false
            let fs = min(prev.fontSize, line.fontSize)
            let gap = prev.rect.minY - line.rect.maxY
            let xOverlap = line.rect.minX < prev.rect.maxX - 1 && line.rect.maxX > prev.rect.minX + 1
            // A fragment on the same row (sub/superscript runs, a run-in heading's continuation).
            let sameRow = !line.vertical && !prev.vertical && !line.tabular && !prev.tabular
                && line.rect.midY >= prev.rect.minY - 1 && line.rect.midY <= prev.rect.maxY + 1
                && (xOverlap || (line.rect.minX >= prev.rect.maxX - 2 && line.rect.minX - prev.rect.maxX < 1.2 * fs))
            if sameRow { current.append(line); continue }
            if line.vertical || prev.vertical { breakHere = true }
            else if prev.tabular != line.tabular { breakHere = true }
            else if gap > max(3, 0.55 * fs) { breakHere = true }                       // blank space above
            else if gap < -0.6 * fs { breakHere = true }                                // not below: new column/flow
            else if !xOverlap { breakHere = true }
            else if abs(prev.fontSize - line.fontSize) > 0.9 { breakHere = true }
            else if prev.bold != line.bold { breakHere = true }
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
            current.append(line)
        }
        flush()

        var out: [LayoutBlock] = []
        for group in groups {
            let rect = group.dropFirst().reduce(group[0].rect) { $0.union($1.rect) }
            var weights: [CGFloat: Int] = [:]
            for l in group { weights[l.fontSize, default: 0] += l.text.count }
            let fontSize = weights.max { $0.value < $1.value }?.key ?? group[0].fontSize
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
            if b.role == .table || b.role == .meta { continue }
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
        return b.rect.width > 0.6 * column.width && words >= 8 || b.text.hasPrefix("•") && words >= 3
    }

    /// Text that lies inside a figure region (above a "Figure N" caption) or a table region
    /// (below a "Table N" caption, or above it) is part of the graphic and stays as it is. The region runs from
    /// the caption to the nearest running text in the caption's column, or to the page margin.
    static func markFigureText(_ blocks: inout [LayoutBlock], pageBoxes: [Int: CGRect], pageColumns: [Int: [CGRect]], bodyFontSize: Double) {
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
                let rows = near.filter { $0.role == .table }.map(\.rect)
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
                guard region.contains(core) else { continue }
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
    /// of a sentence that the previous body block left unfinished.
    static func units(from blocks: [LayoutBlock]) -> [LayoutUnit] {
        var units: [(blocks: [LayoutBlock], text: String)] = []
        var open: Int? = nil
        for block in blocks where block.translate {
            if block.role == .body, let o = open, units[o].blocks.count < 6 {
                let prev = units[o]
                let last = prev.blocks.last!
                let sameSize = abs(last.fontSize - block.fontSize) <= 0.9
                let sideBySide = last.page == block.page && last.rect.minY < block.rect.maxY && block.rect.minY < last.rect.maxY
                    && (last.rect.maxX <= block.rect.minX + 2 || block.rect.maxX <= last.rect.minX + 2)
                let continues = startsLowercase(block.text) || (endsMidSentence(prev.text) && !(block.text.first?.isUppercase ?? false))
                if sameSize, continues, !sideBySide {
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
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let box = page.bounds(for: .mediaBox)
            pages.append(LayoutPage(index: index, width: Double(box.width), height: Double(box.height)))
            let lines = inReadingOrder(inRows(lines(of: page).map { var line = $0; line.rect = full(line.rect, fontSize: line.fontSize); return line }), box: box)
            for l in lines { sizeWeights[Double(l.fontSize), default: 0] += l.text.count }
            perPage.append((index, lines, box))
        }
        let bodyFontSize = sizeWeights.max { $0.value < $1.value }?.key ?? 10
        var pageBoxes: [Int: CGRect] = [:]
        var pageColumns: [Int: [CGRect]] = [:]
        for (index, lines, box) in perPage {
            let cols = columns(for: lines, box: box)
            pageBoxes[index] = box
            pageColumns[index] = cols
            allBlocks.append(contentsOf: blocks(from: lines, page: index, box: box, columns: cols, nextID: &nextID))
        }
        // Before the roles are given: a head read as text ends up in the sentence that goes on below it.
        let heads = Set(runningHeads(in: allBlocks, pages: pages).values.map(\.id))
        for i in allBlocks.indices where heads.contains(allBlocks[i].id) { allBlocks[i].role = .meta; allBlocks[i].translate = false }
        let titleNorm = PDFImporter.titleGuess(document: document).map(NormalizedText.normalizeQuery)
        classify(&allBlocks, bodyFontSize: bodyFontSize, titleNorm: titleNorm)
        markFigureText(&allBlocks, pageBoxes: pageBoxes, pageColumns: pageColumns, bodyFontSize: bodyFontSize)
        let units = units(from: allBlocks)
        return LayoutModel(pages: pages, blocks: allBlocks, units: units)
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
