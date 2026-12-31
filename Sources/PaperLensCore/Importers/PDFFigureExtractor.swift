import Foundation
import PDFKit
import AppKit

/// For PDF-fallback papers: locates "Figure N." / "Table N." captions on the page, renders the
/// region the figure occupies (above a figure caption, below a table caption) and turns the caption
/// paragraph into a figure block with that image. Works for vector and raster figures alike.
public enum PDFFigureExtractor {
    public static let version = "pdffig-1"

    public enum Kind: String, Sendable { case figure, table }

    public struct Result: Sendable {
        public var split = 0                          // paragraphs split at embedded captions
        public var extracted: [String] = []           // paragraph ids converted to figures
        public var skipped: [(String, String)] = []   // (paragraph id, reason)
        public var dropped = 0                        // artifact paragraphs removed (table cells, headers)
    }

    // "2", "S1", "D.1", "3.4", with what stands after it: "2.", "2:", "2 |".
    private static let captionLabel = "(Figure|Fig\\.?|Table)\\s*((?:[A-Z]\\.?)?\\d+(?:\\.\\d+)*|[A-Z])\\s*(?:[.:]\\s+|\\|\\s*)"
    // "Figure 2. Title..." / "Table 1: ..." at the start of a text.
    private static let captionAtStart = try! NSRegularExpression(pattern: "^\(captionLabel)(?=\\S)", options: [.caseInsensitive])
    // Same, anywhere in a text, when preceded by start, whitespace or "(".
    private static let captionAnywhere = try! NSRegularExpression(pattern: "(?:^|(?<=[\\s(]))\(captionLabel)(?=[A-Z⟦])", options: [])
    private static let referenceWords: Set<String> = ["in", "see", "of", "to", "from", "and", "as", "with", "by", "via", "on", "cf", "eg", "ie",
                                                      "at", "for", "than", "per", "vs", "or", "the", "our", "between", "into", "using", "under", "within"]

    /// ("figure" | "table", number) when the paragraph starts like a caption. `anyLength`: something else says that it is one.
    public static func captionInfo(_ text: String, anyLength: Bool = false) -> (Kind, String)? {
        guard let m = captionAtStart.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let kr = Range(m.range(at: 1), in: text), let nr = Range(m.range(at: 2), in: text) else { return nil }
        // "Figure 2. ..." may also be the end of a sentence and the rest of its paragraph; "Figure 2: ..." is a caption of any length.
        if !anyLength, text[nr.upperBound...].drop(while: \.isWhitespace).first == ".", text.split(separator: " ").count > 160 { return nil }
        let kind: Kind = text[kr].lowercased().hasPrefix("tab") ? .table : .figure
        return (kind, String(text[nr]))
    }

    /// Offsets where a caption starts inside the text (references like "in Table 3." are skipped).
    static func captionStarts(in text: String) -> [String.Index] {
        var out: [String.Index] = []
        let ns = text as NSString
        for m in captionAnywhere.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let r = Range(m.range, in: text) else { continue }
            // Word right before the match.
            let before = text[..<r.lowerBound].split(whereSeparator: { $0.isWhitespace }).last.map {
                String($0).lowercased().trimmingCharacters(in: .punctuationCharacters).replacingOccurrences(of: ".", with: "")
            } ?? ""
            if referenceWords.contains(before) { continue }
            // Needs a few words of caption text after it.
            let after = text[r.upperBound...].split(separator: " ")
            if after.count < 3 { continue }
            out.append(r.lowerBound)
        }
        return out
    }

    /// Splits body paragraphs that contain captions in the middle (PDF text runs figure text,
    /// caption and body together). Returns the number of paragraphs split.
    @discardableResult
    public static func splitEmbeddedCaptions(in paper: inout Paper) -> Int {
        let splitter = SentenceSplitter()
        var count = 0
        for si in paper.sections.indices {
            var blocks: [Block] = []
            for block in paper.sections[si].blocks {
                guard case .paragraph(let p) = block else { blocks.append(block); continue }
                let text = p.text
                var starts = captionStarts(in: text)
                if let first = starts.first, first == text.startIndex { starts.removeFirst() }
                guard !starts.isEmpty else { blocks.append(block); continue }

                var bounds: [String.Index] = [text.startIndex] + starts + [text.endIndex]
                bounds = Array(Set(bounds)).sorted()
                var pieces: [String] = []
                for i in 0..<(bounds.count - 1) {
                    let piece = TextNormalizer.collapseWhitespace(String(text[bounds[i]..<bounds[i + 1]]))
                    if !piece.isEmpty { pieces.append(piece) }
                }
                // Drop figure-internal fragments like "(a) Rank (b) Probability" that precede the caption.
                if let first = pieces.first, captionInfo(first) == nil, isFigureFragment(first) { pieces.removeFirst() }
                guard pieces.count >= 1 else { blocks.append(block); continue }

                for (k, piece) in pieces.enumerated() {
                    let pid = k == 0 ? p.id : "\(p.id)c\(k)"
                    let sentences = splitter.split(piece).enumerated().map { Sentence(id: "\(pid)-s\($0.offset + 1)", text: $0.element) }
                    guard !sentences.isEmpty else { continue }
                    blocks.append(.paragraph(Paragraph(id: pid, sentences: sentences, sourceId: p.sourceId)))
                }
                count += 1
            }
            paper.sections[si].blocks = blocks
        }
        return count
    }

    static func isFigureFragment(_ text: String) -> Bool {
        let words = text.split(separator: " ")
        guard words.count <= 14 else { return false }
        if text.range(of: "\\(\\s*[a-h]\\s*\\)", options: .regularExpression) != nil { return true }
        return !text.hasSuffix(".") && words.count <= 6
    }

    /// Caption paragraphs (still plain paragraphs) in reading order.
    public static func candidates(in paper: Paper) -> [Paragraph] {
        var out: [Paragraph] = []
        for section in paper.sections {
            for block in section.blocks {
                if case .paragraph(let p) = block, captionInfo(p.text) != nil { out.append(p) }
            }
        }
        return out
    }

    /// A run of words without math placeholders, used to locate the caption on the page.
    static func searchChunk(_ text: String, fromEnd: Bool) -> String? {
        let words = text.split(separator: " ").map(String.init)
        var runs: [[String]] = [[]]
        for w in words {
            if w.contains("⟦") { runs.append([]) } else { runs[runs.count - 1].append(w) }
        }
        let usable = runs.filter { $0.count >= 3 }
        guard let run = fromEnd ? usable.last : usable.first else { return nil }
        return (fromEnd ? run.suffix(6) : run.prefix(6)).joined(separator: " ")
    }

    /// Renders every caption's figure region into `<directory>/figures/` and rewrites the paper in place.
    public static func extract(document: inout PaperDocument, pdfURL: URL, directory: URL,
                               scale: CGFloat = 3, log: ((String) -> Void)? = nil) throws -> Result {
        guard let pdf = PDFDocument(url: pdfURL) else { throw PDFImporter.PDFImportError.unreadable(pdfURL.path) }
        var result = Result()
        result.split = splitEmbeddedCaptions(in: &document.paper)
        let figuresDir = directory.appendingPathComponent(PaperDocument.figuresDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: figuresDir, withIntermediateDirectories: true)

        var pageCache: [Int: PageLayout] = [:]
        func layout(_ index: Int) -> PageLayout? {
            if let l = pageCache[index] { return l }
            guard let page = pdf.page(at: index) else { return nil }
            let l = PageLayout(page: page)
            pageCache[index] = l
            return l
        }

        var regionTexts: [String] = []
        var takenRegions: [Int: [CGRect]] = [:]
        var nextFigure = (document.paper.sections.flatMap(\.blocks).compactMap { b -> Int? in
            if case .figure(let f) = b { return Int(f.id.dropFirst(3)) } else { return nil }
        }.max() ?? 0) + 1

        for caption in candidates(in: document.paper) {
            guard let (kind, number) = captionInfo(caption.text) else { continue }
            let label = (kind == .table ? "Table " : "Figure ") + number

            var pageIndexes: [Int] = []
            if let sid = caption.sourceId, sid.hasPrefix("page:"), let n = Int(sid.dropFirst(5)) { pageIndexes = [n, n + 1, n - 1] }
            pageIndexes += (0..<pdf.pageCount).filter { !pageIndexes.contains($0) }
            guard let head = searchChunk(caption.text, fromEnd: false) else {
                result.skipped.append((caption.id, L("\(label): nothing to search for")))
                continue
            }
            let tail = searchChunk(caption.text, fromEnd: true)

            var placed = false
            for index in pageIndexes where index >= 0 && index < pdf.pageCount {
                guard let l = layout(index), let headRange = l.text.find(head),
                      let headSel = l.page.selection(for: headRange) else { continue }
                var captionBounds = headSel.bounds(for: l.page)
                // Use the whole first line of the caption (its width decides the column).
                if let full = l.lines.first(where: { $0.contains(CGPoint(x: captionBounds.midX, y: captionBounds.midY)) }) {
                    captionBounds = captionBounds.union(full)
                }
                if let tail, let tailRange = l.text.find(tail), let tailSel = l.page.selection(for: tailRange) {
                    let tb = tailSel.bounds(for: l.page)
                    if tb.maxY <= captionBounds.maxY + 2, captionBounds.maxY - tb.minY < 70 { captionBounds = captionBounds.union(tb) }
                }
                if kind == .table { captionBounds = l.extendCaptionDownward(captionBounds) }
                guard let region = l.figureRegion(for: captionBounds, kind: kind, taken: takenRegions[index] ?? []) else {
                    result.skipped.append((caption.id, L("\(label): area not found (p\(index + 1)) ") + l.diagnostics(for: captionBounds, kind: kind)))
                    placed = true
                    break
                }
                let figID = "fig\(nextFigure)"
                let relative = "\(PaperDocument.figuresDirectoryName)/\(figID).png"
                do {
                    try l.render(region, scale: scale, to: directory.appendingPathComponent(relative))
                } catch {
                    result.skipped.append((caption.id, L("\(label): rendering failed \(error.localizedDescription)")))
                    placed = true
                    break
                }
                nextFigure += 1
                regionTexts.append(l.textInside(region))
                takenRegions[index, default: []].append(region)
                let figure = Figure(id: figID, images: [relative], caption: caption, label: label, sourceId: "page:\(index)")
                if document.paper.replaceBlock(paragraphID: caption.id, with: .figure(figure)) {
                    result.extracted.append(caption.id)
                    let debug = ProcessInfo.processInfo.environment["PAPERLENS_FIGDEBUG"] != nil ? " " + l.diagnostics(for: captionBounds, kind: kind) : ""
                    log?("\(label) -> \(relative) (p\(index + 1), \(Int(region.width))x\(Int(region.height))pt)" + debug)
                } else {
                    result.skipped.append((caption.id, L("\(label): couldn't replace the block")))
                }
                placed = true
                break
            }
            if !placed { result.skipped.append((caption.id, L("\(label): caption not found on the page"))) }
        }
        if !result.extracted.isEmpty, !document.paper.meta.extractorVersion.contains(version) {
            document.paper.meta.extractorVersion += "+\(version)"
        }
        result.dropped = dropArtifactParagraphs(in: &document.paper, regions: regionTexts)
        return result
    }

    /// Removes paragraphs that are table cells or axis labels inside an extracted region, and lines
    /// equal to the running header (paper title).
    static func dropArtifactParagraphs(in paper: inout Paper, regions: [String]) -> Int {
        let title = NormalizedText.normalizeQuery(paper.title.text)
        var dropped = 0
        for si in paper.sections.indices {
            paper.sections[si].blocks.removeAll { block in
                guard case .paragraph(let p) = block else { return false }
                let text = p.text
                let norm = NormalizedText.normalizeQuery(text)
                if !title.isEmpty, norm == title { dropped += 1; return true }
                let words = text.split(separator: " ")
                guard words.count < 60, let probe = searchChunk(text, fromEnd: false) else { return false }
                let q = NormalizedText.normalizeQuery(probe)
                if !q.isEmpty, regions.contains(where: { $0.contains(q) }) { dropped += 1; return true }
                return false
            }
        }
        return dropped
    }

    // MARK: - Page geometry

    final class PageLayout {
        let page: PDFPage
        let box: CGRect
        let text: NormalizedText
        /// Bounds of every text line (page space).
        let lines: [CGRect]
        /// Lines whose words are separated by large horizontal gaps: table rows, axis ticks, legends.
        let tabular: Set<Int>
        /// Lines that begin with "(a)": the first ones of the captions of parts.
        let parts: [CGRect]
        /// Lines of code.
        let code: Set<Int>
        /// The size of the text, when it is known. Much smaller lines are words of a figure.
        let bodyFontSize: CGFloat
        /// Body text area: union of the wide lines.
        let textArea: CGRect
        let twoColumn: Bool

        init(page: PDFPage, bodyFontSize: CGFloat = 0) {
            self.page = page
            self.bodyFontSize = bodyFontSize
            let box = page.bounds(for: .mediaBox)
            self.box = box
            self.text = NormalizedText(page.string ?? "")
            var lines: [CGRect] = []
            var tabular = Set<Int>(), parts: [CGRect] = [], lengths: [Int] = []
            let pageText = (page.string ?? "") as NSString
            var cursor = 0
            if let all = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)) {
                for line in all.selectionsByLine() {
                    var b = line.bounds(for: page)
                    guard b.width > 2, b.height > 2 else { continue }
                    if b.height < 7 { b = LayoutExtractor.full(b, fontSize: LayoutExtractor.fontInfo(of: line, fallbackHeight: b.height).0) }
                    // Locate this line's characters in the page string (lines come in page-string order).
                    var start = -1
                    if let str = line.string?.trimmingCharacters(in: .newlines), !str.isEmpty, cursor < pageText.length {
                        let r = pageText.range(of: str, options: [], range: NSRange(location: cursor, length: pageText.length - cursor))
                        if r.location != NSNotFound { start = r.location; cursor = r.location + r.length }
                    }
                    if b.width > 0.25 * box.width, start >= 0, let str = line.string?.trimmingCharacters(in: .newlines),
                       Self.hasLargeGap(page: page, start: start, text: str) {
                        tabular.insert(lines.count)
                    }
                    if line.string?.range(of: "^\\s*\\([a-z]\\)\\s", options: .regularExpression) != nil { parts.append(b) }
                    lines.append(b)
                    let text = (line.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    lengths.append(text.unicodeScalars.contains { $0.value >= 0x2E80 } ? 0 : text.count)
                }
            }
            self.lines = lines
            self.tabular = tabular
            self.parts = parts
            // PDFKit does not know the names of embedded fonts. But where every letter is as wide as the next, width by length is the same
            // for lines of any length. In no other font do four lines agree to a ten-thousandth of a point. (Chinese is left out.)
            let widths = Dictionary(grouping: lines.indices.filter { lengths[$0] >= 8 }, by: { (10000 * lines[$0].width / CGFloat(lengths[$0])).rounded() })
            code = Set(widths.values.filter { same in same.count >= 4 && Set(same.map { lengths[$0] }).count >= 3 }.flatMap { $0 })
            let wide = lines.filter { $0.width > 0.25 * box.width }
            let area = wide.dropFirst().reduce(wide.first ?? box.insetBy(dx: 50, dy: 50)) { $0.union($1) }
            self.textArea = area
            // Two columns when many lines are narrower than half the text area and sit in both halves.
            let narrow = wide.filter { $0.width < 0.55 * area.width }
            let left = narrow.filter { $0.midX < area.midX }.count
            let right = narrow.filter { $0.midX >= area.midX }.count
            self.twoColumn = left >= 3 && right >= 3
        }

        /// Column (x-range) the caption belongs to: full text width for wide captions, captions over both columns or single-column pages.
        func column(for caption: CGRect) -> CGRect {
            if caption.width > textArea.width { return CGRect(x: caption.minX, y: textArea.minY, width: caption.width, height: textArea.height) }   // next to no text
            if !twoColumn || caption.width > 0.6 * textArea.width || caption.minX < textArea.midX - 20 && caption.maxX > textArea.midX + 20 { return textArea }
            let half = textArea.width / 2
            return caption.midX < textArea.midX
                ? CGRect(x: textArea.minX, y: textArea.minY, width: half, height: textArea.height)
                : CGRect(x: textArea.midX, y: textArea.minY, width: half, height: textArea.height)
        }

        /// True when consecutive words on the line are more than 14pt apart (table cells, tick labels).
        static func hasLargeGap(page: PDFPage, start: Int, text: String) -> Bool {
            var offset = 0
            var previousMaxX: CGFloat? = nil
            for word in text.split(separator: " ", omittingEmptySubsequences: false) {
                let length = word.utf16.count
                if length > 0, let sel = page.selection(for: NSRange(location: start + offset, length: length)) {
                    let wb = sel.bounds(for: page)
                    if wb.width > 0 {
                        if let p = previousMaxX, wb.minX - p > 14 { return true }
                        previousMaxX = wb.maxX
                    }
                }
                offset += length + 1
            }
            return false
        }

        private func bodyLines(in col: CGRect) -> [CGRect] {
            lines.enumerated().filter { (i, line) in
                !tabular.contains(i) && !code.contains(i) && line.height > 0.6 * bodyFontSize && line.midX >= col.minX - 2 && line.midX <= col.maxX + 2 && line.width > 0.8 * col.width
            }.map(\.element)
        }

        /// Most of the lines are code.
        func isCode(_ region: CGRect) -> Bool {
            let inside = lines.indices.filter { region.contains(CGPoint(x: lines[$0].midX, y: lines[$0].midY)) }
            return inside.filter(code.contains).count * 2 > inside.count
        }

        /// "(a) ..." right above the caption of the whole figure, or beside "(b) ...".
        private func isPartCaption(_ run: CGRect, above caption: CGRect) -> Bool {
            parts.contains { abs($0.maxY - run.maxY) < 1 && $0.minX < run.minX + 1 && $0.maxX > run.minX }
                && (run.minY - caption.maxY < 30 || parts.contains { abs($0.maxY - run.maxY) < 4 && ($0.minX > run.maxX || $0.maxX < run.minX) })
        }

        /// Runs of at least three consecutive body lines (real paragraphs). Table rows and figure
        /// titles are wide too, but they do not come in tight runs. Captions of the parts of a figure do.
        private func paragraphRuns(in col: CGRect, caption: CGRect?) -> [CGRect] {
            let body = bodyLines(in: col).sorted { $0.maxY > $1.maxY }
            var runs: [[CGRect]] = []
            for line in body {
                if let last = runs.last?.last, last.minY - line.maxY < 0.9 * max(line.height, last.height) {
                    runs[runs.count - 1].append(line)
                } else {
                    runs.append([line])
                }
            }
            return runs.filter { $0.count >= 3 }.map { run in run.dropFirst().reduce(run[0]) { $0.union($1) } }
                .filter { run in caption.map { !isPartCaption(run, above: $0) } ?? true }
        }

        /// Blocks that end a figure region: paragraph runs of the column, or of either column for a
        /// full-width region on a two-column page.
        private func stopLines(for col: CGRect, caption: CGRect? = nil) -> [CGRect] {
            if twoColumn, col.width > 0.9 * textArea.width {
                let half = textArea.width / 2
                let left = CGRect(x: textArea.minX, y: textArea.minY, width: half, height: textArea.height)
                let right = CGRect(x: textArea.midX, y: textArea.minY, width: half, height: textArea.height)
                return [left, right, col].flatMap { paragraphRuns(in: $0, caption: caption) }
            }
            return paragraphRuns(in: col, caption: caption)
        }

        /// Normalized text of the lines that lie inside a region (used to drop table cells / axis labels
        /// that the text extraction turned into paragraphs).
        func textInside(_ region: CGRect) -> String {
            guard let all = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)) else { return "" }
            var parts: [String] = []
            for line in all.selectionsByLine() {
                let b = line.bounds(for: page)
                if region.contains(CGPoint(x: b.midX, y: b.midY)), let t = line.string { parts.append(t) }
            }
            return NormalizedText(parts.joined(separator: " ")).normalized
        }

        /// Region above a figure caption (or below a table caption) up to the nearest body-text line.
        /// Widens to the full text width when the other column is empty beside it. `toPageTop`: with no text above, a figure
        /// has the whole page above its caption; else it ends where the wide lines of the page end, which may be its own words.
        func figureRegion(for caption: CGRect, kind: PDFFigureExtractor.Kind, taken: [CGRect] = [], toPageTop: Bool = false) -> CGRect? {
            var col = column(for: caption)
            var region = regionInColumn(col, caption: caption, kind: kind, taken: taken, toPageTop: toPageTop)
            guard var r = region else { return nil }
            // A full-width figure with a short caption: the caption is centered on the page (not on
            // its column) and no body text sits beside the region in the other column.
            let centeredOnPage = abs(caption.midX - textArea.midX) < 0.08 * textArea.width
                && caption.minX > col.minX + 10 && caption.maxX < col.maxX - 10
            if twoColumn, col.width < 0.9 * textArea.width, centeredOnPage {
                let other = col.minX < textArea.midX
                    ? CGRect(x: textArea.midX, y: textArea.minY, width: textArea.width / 2, height: textArea.height)
                    : CGRect(x: textArea.minX, y: textArea.minY, width: textArea.width / 2, height: textArea.height)
                let besides = bodyLines(in: other).filter { $0.maxY > r.minY && $0.minY < r.maxY }
                if besides.isEmpty {
                    col = textArea
                    region = regionInColumn(col, caption: caption, kind: kind, taken: taken, toPageTop: toPageTop)
                    if let full = region, full.height >= r.height * 0.8 { r = full }
                }
            }
            return r.intersection(box)
        }

        /// The table under its caption. nil when its rows stand over it: those nearer to the caption are its own.
        func table(under caption: CGRect) -> CGRect? {
            let col = column(for: caption), rows = tabular.map { lines[$0] }.filter { $0.midX >= col.minX - 2 && $0.midX <= col.maxX + 2 }
            guard let below = rows.filter({ $0.maxY <= caption.minY + 1 }).map({ caption.minY - $0.maxY }).min(), below < 40,
                  below <= rows.filter({ $0.minY >= caption.maxY - 1 }).map({ $0.minY - caption.maxY }).min() ?? .infinity else { return nil }
            return figureRegion(for: caption, kind: .table)
        }

        func diagnostics(for caption: CGRect, kind: PDFFigureExtractor.Kind) -> String {
            let col = column(for: caption)
            let runs = stopLines(for: col).sorted { $0.maxY > $1.maxY }
            func r(_ x: CGRect) -> String { "[\(Int(x.minX))..\(Int(x.maxX)) x \(Int(x.minY))..\(Int(x.maxY))]" }
            let near: String
            switch kind {
            case .figure: near = runs.filter { $0.minY >= caption.maxY - 1 }.map(r).suffix(2).joined(separator: " ")
            case .table: near = runs.filter { $0.maxY <= caption.minY + 1 }.map(r).prefix(2).joined(separator: " ")
            }
            let tab = tabular.count
            return "caption=\(r(caption)) col=\(r(col)) twoCol=\(twoColumn) tabularLines=\(tab)/\(lines.count) nearRuns=\(near)"
        }

        private func regionInColumn(_ col: CGRect, caption: CGRect, kind: PDFFigureExtractor.Kind, taken: [CGRect], toPageTop: Bool) -> CGRect? {
            // Paragraph runs and regions already cut out on this page both end a region.
            let overlapping = taken.filter { min($0.maxX, col.maxX) - max($0.minX, col.minX) > 12 }
            let body = stopLines(for: col, caption: kind == .figure ? caption : nil) + overlapping
            let pad: CGFloat = 3
            switch kind {
            case .figure:
                let above = body.filter { $0.minY >= caption.maxY - 1 }
                let top = above.map(\.minY).min() ?? (toPageTop ? box.maxY - 20 : min(box.maxY - 20, textArea.maxY + 8))
                let region = CGRect(x: col.minX - 2, y: caption.maxY + pad, width: col.width + 4, height: top - caption.maxY - 2 * pad)
                return region.height >= (toPageTop ? 8 : 40) ? region : nil
            case .table:
                let below = body.filter { $0.maxY <= caption.minY + 1 }
                var bottom = below.map(\.maxY).max() ?? max(box.minY + 20, textArea.minY - 8)
                // A table is a tight cluster of tabular rows right under its caption; end the region there.
                if let clusterBottom = tabularClusterBottom(below: caption, in: col), clusterBottom > bottom { bottom = clusterBottom }
                let region = CGRect(x: col.minX - 2, y: bottom + pad, width: col.width + 4, height: caption.minY - bottom - 2 * pad)
                return region.height >= 20 ? region : nil
            }
        }

        /// Grows a table caption through the tightly spaced, non-tabular lines directly under its first line.
        func extendCaptionDownward(_ caption: CGRect) -> CGRect {
            var result = caption
            let col = column(for: caption)
            let candidates = lines.enumerated()
                .filter { (i, l) in !tabular.contains(i) && l.midX >= col.minX - 2 && l.midX <= col.maxX + 2 && l.maxY <= caption.minY + 2 }
                .map(\.element)
                .sorted { $0.maxY > $1.maxY }
            var last = caption
            for line in candidates {
                if last.minY - line.maxY > 0.9 * max(line.height, last.height) { break }
                if abs(line.minX - caption.minX) > 20 { break }   // centered table header, not caption text
                result = result.union(line)
                last = line
                if result.height > 90 { break }
            }
            return result
        }

        /// Bottom edge of the run of tabular rows that starts within 40pt below the caption.
        private func tabularClusterBottom(below caption: CGRect, in col: CGRect) -> CGFloat? {
            let rows = lines.enumerated()
                .filter { (i, l) in tabular.contains(i) && l.midX >= col.minX - 2 && l.midX <= col.maxX + 2 && l.maxY <= caption.minY + 1 }
                .map(\.element)
                .sorted { $0.maxY > $1.maxY }
            guard let first = rows.first, caption.minY - first.maxY < 40 else { return nil }
            var last = first
            for row in rows.dropFirst() {
                if last.minY - row.maxY > 2.5 * max(row.height, last.height) { break }
                last = row
            }
            return last.minY - 10   // descenders and the bottom rule
        }

        /// Renders the whole page at `scale` and crops the region (page space) into a PNG file.
        func render(_ region: CGRect, scale: CGFloat, to url: URL) throws {
            let size = NSSize(width: box.width * scale, height: box.height * scale)
            let image = page.thumbnail(of: size, for: .mediaBox)
            var proposed = NSRect(origin: .zero, size: size)
            guard let cg = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
                throw NSError(domain: "PaperLens", code: 2, userInfo: [NSLocalizedDescriptionKey: "page render failed"])
            }
            let sx = CGFloat(cg.width) / box.width
            let sy = CGFloat(cg.height) / box.height
            let crop = CGRect(x: (region.minX - box.minX) * sx,
                              y: (box.maxY - region.maxY) * sy,
                              width: region.width * sx,
                              height: region.height * sy).integral
            guard let cropped = cg.cropping(to: crop) else {
                throw NSError(domain: "PaperLens", code: 3, userInfo: [NSLocalizedDescriptionKey: "crop failed"])
            }
            let rep = NSBitmapImageRep(cgImage: cropped)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "PaperLens", code: 4, userInfo: [NSLocalizedDescriptionKey: "png encode failed"])
            }
            try png.write(to: url, options: .atomic)
        }
    }
}
