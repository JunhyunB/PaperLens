import Foundation
import PDFKit

/// Fallback importer for PDFs that have no arXiv HTML. Text-layer heuristics only:
/// paragraphs and headings are recovered, equations stay as text, figures are left to the PDF panel.
public enum PDFImporter {
    public static let extractorVersion = "pdfkit-1"

    public enum PDFImportError: Error, LocalizedError {
        case unreadable(String)
        case noText

        public var errorDescription: String? {
            switch self {
            case .unreadable(let p): return L("Couldn't open the PDF: \(p)")
            case .noText: return L("This PDF has no text layer (scans are not supported)")
            }
        }
    }

    private static let arxivStamp = try! NSRegularExpression(pattern: "arXiv:\\s*(\\d{4}\\.\\d{4,5})(v\\d+)?", options: [.caseInsensitive])

    /// Looks for the "arXiv:2404.16130v1 [cs.CL] ..." stamp on the first pages.
    public static func detectArxivID(in document: PDFDocument) -> ArxivID? {
        for index in 0..<min(2, document.pageCount) {
            guard let text = document.page(at: index)?.string else { continue }
            if let m = arxivStamp.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(m.range(at: 1), in: text) {
                var version: Int? = nil
                if m.range(at: 2).location != NSNotFound, let vr = Range(m.range(at: 2), in: text) {
                    version = Int(text[vr].dropFirst())
                }
                return ArxivID(base: String(text[r]), version: version)
            }
        }
        return nil
    }

    public static func detectArxivID(at url: URL) -> ArxivID? {
        guard let doc = PDFDocument(url: url) else { return nil }
        return detectArxivID(in: doc)
    }

    /// Parses the PDF into a Paper, copies it into the directory as paper.pdf, writes translation.json.
    public static func importPaper(pdfURL: URL, into directory: URL, extractFigures: Bool = true) throws -> PaperDocument {
        guard let document = PDFDocument(url: pdfURL) else { throw PDFImportError.unreadable(pdfURL.path) }
        let data = try Data(contentsOf: pdfURL)
        let hash = Hashing.sha256(data)
        var paper = try parse(document: document, id: "pdf-" + String(hash.prefix(12)), sourceURL: pdfURL)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("paper.pdf")
        if target != pdfURL { try data.write(to: target, options: .atomic) }
        paper.meta.pdfPath = "paper.pdf"
        var translation = Translation()
        if let existing = try? PaperDocument.load(from: directory) { translation = existing.translation }
        var doc = PaperDocument(paper: paper, translation: translation)
        if extractFigures {
            _ = try? PDFFigureExtractor.extract(document: &doc, pdfURL: target, directory: directory)
        }
        try doc.save(to: directory)
        return doc
    }

    // MARK: - Parsing

    // "3 Methods", "3.1. Setup", "A. Related Work", "A.2 Details", "Appendix B Proofs". A single letter needs a dot.
    static let headingNumbered = try! NSRegularExpression(pattern: "^(?:(\\d+(?:\\.\\d+)*)\\.?|([A-Z](?:\\.\\d+)*)\\.|(Appendix [A-Z]))\\s+([A-Z][^.]{1,70})$")
    static let knownHeadings: Set<String> = ["abstract", "introduction", "related work", "background", "method", "methods", "methodology",
                                             "experiments", "experimental setup", "results", "discussion", "conclusion", "conclusions",
                                             "references", "acknowledgements", "acknowledgments", "appendix", "limitations", "ethics statement",
                                             "broader impact", "preliminaries", "approach", "evaluation", "analysis", "future work"]

    public static func parse(document: PDFDocument, id: String, sourceURL: URL) throws -> Paper {
        var lines: [(text: String, page: Int)] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), let text = page.string else { continue }
            for raw in text.components(separatedBy: .newlines) {
                let line = TextNormalizer.collapseWhitespace(raw)
                if isNoise(line) { continue }
                lines.append((line, index))
            }
            lines.append(("", index))   // page boundary
        }
        guard lines.contains(where: { !$0.text.isEmpty }) else { throw PDFImportError.noText }

        let title = titleGuess(document: document) ?? sourceURL.deletingPathExtension().lastPathComponent
        let titleNorm = NormalizedText.normalizeQuery(title)
        lines.removeAll { !$0.text.isEmpty && NormalizedText.normalizeQuery($0.text) == titleNorm && $0.page > 0 }
        let median = medianLength(lines.filter { !$0.text.isEmpty }.map(\.text))

        // 1. Group lines into raw paragraphs, remembering the page they start on.
        var paragraphs: [(text: String, heading: Bool, page: Int)] = []
        var buffer: [String] = []
        var bufferPage = 0
        func flushBuffer() {
            let joined = joinLines(buffer)
            if !joined.isEmpty { paragraphs.append((joined, false, bufferPage)) }
            buffer = []
        }
        for (i, entry) in lines.enumerated() {
            let line = entry.text
            if line.isEmpty { continue }
            if looksLikeHeading(line) {
                flushBuffer()
                paragraphs.append((line, true, entry.page))
                continue
            }
            if PDFFigureExtractor.captionInfo(line) != nil { flushBuffer() }   // captions start their own paragraph
            if buffer.isEmpty { bufferPage = entry.page }
            buffer.append(line)
            let endsSentence = line.last.map { ".?!".contains($0) } ?? false
            let short = Double(line.count) < 0.72 * median
            let next = lines.dropFirst(i + 1).first { !$0.text.isEmpty }?.text ?? ""
            let nextStartsUpper = next.first.map { $0.isUppercase } ?? false
            if endsSentence, short, nextStartsUpper || looksLikeHeading(next) { flushBuffer() }
        }
        flushBuffer()

        // 2. Walk paragraphs into title / abstract / sections.
        let splitter = SentenceSplitter()
        var counters: [String: Int] = [:]
        func next(_ prefix: String) -> String { let n = (counters[prefix] ?? 0) + 1; counters[prefix] = n; return "\(prefix)\(n)" }
        func makeParagraph(_ text: String, page: Int? = nil) -> Paragraph? {
            let pieces = splitter.split(text)
            guard !pieces.isEmpty else { return nil }
            let pid = next("p")
            return Paragraph(id: pid, sentences: pieces.enumerated().map { Sentence(id: "\(pid)-s\($0.offset + 1)", text: $0.element) },
                             sourceId: page.map { "page:\($0)" })
        }

        let titleParagraph = makeParagraph(title) ?? Paragraph(id: next("p"), sentences: [Sentence(id: "p0-s1", text: title)])
        var abstract: Paragraph? = nil
        var sections: [Section] = []
        var current = Section(id: next("sec"), level: 1)
        var inReferences = false
        var seenBody = false

        for (index, item) in paragraphs.enumerated() {
            if item.heading {
                let lower = item.text.lowercased()
                if lower == "abstract" {
                    if let nextItem = paragraphs.dropFirst(index + 1).first(where: { !$0.heading }) {
                        abstract = makeParagraph(nextItem.text, page: nextItem.page)
                    }
                    continue
                }
                if lower.hasPrefix("references") || lower.hasPrefix("bibliography") { inReferences = true; continue }
                if lower.hasPrefix("appendix") || headingNumbered.firstMatch(in: item.text, range: NSRange(item.text.startIndex..., in: item.text)) != nil {
                    inReferences = false
                }
                if inReferences { continue }
                if !current.isEmpty { sections.append(current) }
                let (number, text) = splitHeading(item.text)
                current = Section(id: next("sec"), level: number.map { $0.filter { $0 == "." }.count + 1 } ?? 1,
                                  number: number, heading: makeParagraph(text, page: item.page))
                seenBody = true
                continue
            }
            if inReferences { continue }
            if !seenBody {
                // Front matter before the first heading: skip author blocks, keep the abstract if unlabeled.
                if abstract == nil, item.text.count > 300, !item.text.contains("@") {
                    abstract = makeParagraph(item.text, page: item.page)
                }
                continue
            }
            if abstract != nil, let a = abstract, a.text == item.text { continue }
            if let p = makeParagraph(item.text, page: item.page) { current.blocks.append(.paragraph(p)) }
        }
        if !current.isEmpty { sections.append(current) }

        return Paper(id: id, source: .pdf, arxivId: nil, title: titleParagraph, authors: [], abstract: abstract,
                     sections: sections, inlineMath: [:],
                     meta: PaperMeta(extractorVersion: extractorVersion, sourceURL: sourceURL.absoluteString))
    }

    // MARK: - Heuristics

    static func isNoise(_ line: String) -> Bool {
        if line.count < 2 { return true }
        if line.allSatisfy({ $0.isNumber || $0.isWhitespace }) { return true }
        if line.lowercased().hasPrefix("arxiv:") { return true }
        if let f = line.first, "∗†‡§¶".contains(f) { return true }   // author notes
        if line.contains("@") && line.count < 120 { return true }
        if line.lowercased().hasPrefix("preprint") || line.lowercased().hasPrefix("under review") { return true }
        return false
    }

    static func looksLikeHeading(_ line: String) -> Bool {
        guard !line.isEmpty, line.count <= 90, !line.hasSuffix(".") else { return false }
        let lower = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        if knownHeadings.contains(lower) { return true }
        let (number, text) = splitHeading(line)
        return number != nil && isPlausibleHeadingText(text, number: number)
    }

    /// Headings are short and mostly Title Case; body lines and table rows are not. A short
    /// sentence-case heading ("D.2 Empirical validation") passes when it carries a section number.
    public static func isPlausibleHeadingText(_ text: String, number: String? = nil) -> Bool {
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty, words.count <= 10, !text.hasSuffix("-") else { return false }
        if knownHeadings.contains(text.lowercased()) { return true }
        if let number, words.count <= 5, number.contains(".") || number.hasPrefix("Appendix") || Int(number) != nil { return true }
        let small: Set<String> = ["a", "an", "the", "of", "and", "for", "to", "in", "on", "via", "with", "at", "by", "from", "or", "vs", "vs.", "as", "is", "are", "its"]
        let significant = words.filter { !small.contains($0.lowercased()) }
        guard !significant.isEmpty else { return false }
        let capitalized = significant.filter { w in
            guard let f = w.first else { return false }
            return f.isUppercase || f.isNumber || !f.isLetter
        }.count
        return Double(capitalized) / Double(significant.count) >= 0.6
    }

    static func splitHeading(_ line: String) -> (String?, String) {
        guard let m = headingNumbered.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let tr = Range(m.range(at: 4), in: line) else { return (nil, line) }
        for g in 1...3 where m.range(at: g).location != NSNotFound {
            if let nr = Range(m.range(at: g), in: line) { return (String(line[nr]), String(line[tr])) }
        }
        return (nil, line)
    }

    /// Demotes sections whose "heading" is really a body line or table row (older imports), merging
    /// them back into the previous section. Returns the number of sections demoted.
    @discardableResult
    public static func repairFalseHeadings(in paper: inout Paper) -> Int {
        let splitter = SentenceSplitter()
        var out: [Section] = []
        var demoted = 0
        for section in paper.sections {
            guard let heading = section.heading, !isPlausibleHeadingText(heading.text, number: section.number) else {
                out.append(section)
                continue
            }
            demoted += 1
            var text = ((section.number.map { $0 + " " } ?? "") + heading.text)
            var rest = section.blocks
            // Re-join a hyphenated or lowercase continuation that became the next paragraph.
            if case .paragraph(let next)? = rest.first, text.hasSuffix("-") || (next.text.first?.isLowercase ?? false) {
                if text.hasSuffix("-"), let f = next.text.first, f.isLowercase { text.removeLast() } else { text += " " }
                text += next.text
                rest.removeFirst()
            }
            let sentences = splitter.split(text).enumerated().map { Sentence(id: "\(heading.id)-s\($0.offset + 1)", text: $0.element) }
            var blocks: [Block] = []
            if !sentences.isEmpty { blocks.append(.paragraph(Paragraph(id: heading.id, sentences: sentences, sourceId: heading.sourceId))) }
            blocks.append(contentsOf: rest)
            if out.isEmpty {
                out.append(Section(id: section.id, level: section.level, number: nil, heading: nil, blocks: blocks, sourceId: section.sourceId))
            } else {
                out[out.count - 1].blocks.append(contentsOf: blocks)
            }
        }
        paper.sections = out
        return demoted
    }

    static func joinLines(_ lines: [String]) -> String {
        var out = ""
        for line in lines {
            if out.hasSuffix("-"), let f = line.first, f.isLowercase {
                out.removeLast()
                out += line
            } else {
                out += (out.isEmpty ? "" : " ") + line
            }
        }
        return TextNormalizer.collapseWhitespace(out)
    }

    static func medianLength(_ lines: [String]) -> Double {
        let sorted = lines.map(\.count).sorted()
        guard !sorted.isEmpty else { return 80 }
        return Double(sorted[sorted.count / 2])
    }

    /// Largest-font text on the first page.
    static func titleGuess(document: PDFDocument) -> String? {
        guard let attributed = document.page(at: 0)?.attributedString else { return nil }
        var runs: [FontRun] = []
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            runs.append(FontRun(size: font.pointSize, text: (attributed.string as NSString).substring(with: range)))
        }
        return titleGuess(runs: runs)
    }

    /// A stretch of page text in one font size.
    struct FontRun {
        var size: CGFloat
        var text: String
    }

    static func titleGuess(runs: [FontRun]) -> String? {
        // Try font sizes from largest down; skip the vertical arXiv stamp and junk.
        for size in Set(runs.map(\.size)).sorted(by: >).prefix(4) {
            if let title = smallCapsTitle(runs: runs, capital: size) { return title }
            let text = runs.filter { abs($0.size - size) < 0.5 }.map(\.text).joined()
            let cleaned = TextNormalizer.collapseWhitespace(text)
            if cleaned.lowercased().contains("arxiv:") { continue }
            if isTitleLength(cleaned) { return cleaned }
        }
        return nil
    }

    private static func isTitleLength(_ text: String) -> Bool { text.count >= 8 && text.count <= 250 && text.contains(" ") }

    /// A title set in small caps (ICLR style): the text layer holds capitals in two sizes, "G" at 17pt
    /// and "RAPH" at 14pt, so one size alone gives only some of the letters. Reads the lines that mix
    /// both sizes and puts the smaller capitals back in lowercase. `capital` is the size of the initials.
    static func smallCapsTitle(runs: [FontRun], capital: CGFloat) -> String? {
        // Font expansion makes the size drift a little from line to line.
        func isCapital(_ size: CGFloat) -> Bool { abs(size / capital - 1) <= 0.04 }
        func isSmall(_ size: CGFloat) -> Bool { (0.7...0.88).contains(size / capital) }

        struct Line {
            var text = "", capitals = 0, smalls = 0, lowercase = 0, foreign = 0
            var fits: Bool { foreign == 0 && capitals + smalls > 0 && lowercase * 2 <= capitals + smalls }
        }
        var lines = [Line()]
        for run in runs {
            let capital = isCapital(run.size), small = isSmall(run.size)
            for (i, piece) in run.text.components(separatedBy: .newlines).enumerated() {
                if i > 0 { lines.append(Line()) }
                let upper = piece.filter(\.isUppercase).count, lower = piece.filter(\.isLowercase).count
                lines[lines.count - 1].lowercase += lower
                if capital {
                    lines[lines.count - 1].capitals += upper
                    lines[lines.count - 1].text += piece
                } else if small {
                    lines[lines.count - 1].smalls += upper
                    lines[lines.count - 1].text += piece.lowercased()
                } else if upper + lower > 0 {
                    lines[lines.count - 1].foreign += upper + lower
                }   // else: a footnote mark or a margin line number, not part of the title
            }
        }
        guard let mixed = lines.firstIndex(where: { $0.fits && $0.capitals > 0 && $0.smalls >= 2 }) else { return nil }
        // The neighbours may hold one size only ("RESENTATIONS" after "REP-").
        var first = mixed, last = mixed
        while first > 0, lines[first - 1].fits { first -= 1 }
        while last + 1 < lines.count, lines[last + 1].fits { last += 1 }
        let title = joinLines(lines[first...last].map { TextNormalizer.collapseWhitespace($0.text) })
        return isTitleLength(title) ? title : nil
    }
}
