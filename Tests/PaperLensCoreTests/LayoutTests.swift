import XCTest
import PDFKit
import AppKit
@testable import PaperLensCore

final class LayoutTests: XCTestCase {
    // MARK: LaTeX plain text

    func testLaTeXPlainText() {
        XCTAssertEqual(LaTeXPlainText.render("\\alpha + \\beta_1"), "α + β₁")
        XCTAssertEqual(LaTeXPlainText.render("h_m^{(l-1)}"), "hₘ⁽ˡ⁻¹⁾")
        XCTAssertEqual(LaTeXPlainText.render("\\frac{QK^T}{\\sqrt{d_k}}"), "QKᵀ/√dₖ")
        XCTAssertEqual(LaTeXPlainText.render("\\mathbf{W}_{\\text{down}} \\in \\mathbb{R}^{d \\times n}"), "W_(down) ∈ ℝ^(d × n)")
        XCTAssertEqual(LaTeXPlainText.render("x^2 + y^{10}"), "x² + y¹⁰")
        let (text, ranges) = LaTeXPlainText.substitute("값은 ⟦m1⟧ 이고 ⟦m2⟧ 이다", inlineMath: ["m1": "\\sigma_i", "m2": "k"])
        XCTAssertEqual(text, "값은 σᵢ 이고 k 이다")
        XCTAssertEqual(ranges.count, 2)
        XCTAssertEqual((text as NSString).substring(with: ranges[0]), "σᵢ")
    }

    // MARK: Extraction on a generated two-column PDF

    static let paragraphs = [
        "Large language models increasingly mediate access to scientific and technical knowledge. By answering expert-level questions, they support a wide range of applications. At the same time, these capabilities introduce dual-use risks that call for unlearning methods.",
        "Existing unlearning methods have largely been formulated around a forget set and a retain set, where the forget set specifies the target knowledge to be reduced. These methods typically define unlearning through losses on both sets.",
        "Recent work has begun to address this question using tools from mechanistic interpretability, especially sparse autoencoders, which decompose model activations into sparse and interpretable features. These methods can localize activation patterns.",
    ]

    static func makePDF(figure: Bool = false) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("layout-test-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: url as CFURL), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw NSError(domain: "test", code: 1)
        }
        ctx.beginPDFPage(nil)
        func draw(_ text: String, font: CTFont, in rect: CGRect, align: CTTextAlignment = .justified) {
            var a = align
            let style = CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: &a)], 1)
            let attr = NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font,
                                                                     kCTParagraphStyleAttributeName as NSAttributedString.Key: style])
            let fs = CTFramesetterCreateWithAttributedString(attr)
            let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
            ctx.textMatrix = .identity
            CTFrameDraw(frame, ctx)
        }
        let body = CTFontCreateWithName("TimesNewRomanPSMT" as CFString, 10, nil)
        let bold = CTFontCreateWithName("TimesNewRomanPS-BoldMT" as CFString, 14, nil)
        draw("A Title For The Test Paper", font: bold, in: CGRect(x: 72, y: 700, width: 468, height: 30), align: .center)
        draw("1 Introduction", font: CTFontCreateWithName("TimesNewRomanPS-BoldMT" as CFString, 12, nil), in: CGRect(x: 72, y: 660, width: 230, height: 16), align: .natural)
        // Left column: two paragraphs separated by a blank line; right column: the third one.
        draw(paragraphs[0], font: body, in: CGRect(x: 72, y: 560, width: 230, height: 90))
        draw(paragraphs[1], font: body, in: CGRect(x: 72, y: 470, width: 230, height: 80))
        draw(paragraphs[2], font: body, in: CGRect(x: 310, y: 560, width: 230, height: 90))
        if figure {
            // A drawing under the third paragraph, and its caption.
            ctx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.7, alpha: 1))
            ctx.fill([CGRect(x: 330, y: 380, width: 60, height: 120), CGRect(x: 440, y: 380, width: 60, height: 90)])
            draw("Figure 4: Two bars of different height, drawn for this test and explained in two lines of text.", font: body, in: CGRect(x: 310, y: 330, width: 230, height: 30))
        }
        draw("1", font: body, in: CGRect(x: 300, y: 40, width: 20, height: 14), align: .center)
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    func testExtractBlocksAndUnits() throws {
        let url = try Self.makePDF()
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        let layout = LayoutExtractor.extract(document: pdf)
        let translatable = layout.blocks.filter(\.translate)
        let bodies = translatable.filter { $0.role == .body }
        XCTAssertEqual(bodies.count, 3, "three body paragraphs: \(bodies.map { String($0.text.prefix(30)) })")
        XCTAssertTrue(translatable.contains { $0.role == .heading && $0.text.hasPrefix("A Title") })
        XCTAssertTrue(translatable.contains { $0.role == .heading && $0.text == "1 Introduction" })
        XCTAssertTrue(layout.blocks.contains { !$0.translate && $0.text == "1" }, "page number skipped")
        // PDFKit decides the reading order; every paragraph must come back whole.
        XCTAssertEqual(Set(bodies.map { NormalizedText.normalizeQuery($0.text) }), Set(Self.paragraphs.map(NormalizedText.normalizeQuery)))
        for b in bodies {
            XCTAssertGreaterThanOrEqual(b.lines.count, 3)
            XCTAssertEqual(b.fontSize, 10, accuracy: 0.6)
        }
        XCTAssertEqual(layout.units.count, translatable.count)

        let paper = LayoutExtractor.buildPaper(layout: layout, document: pdf, id: "t", sourceURL: url)
        XCTAssertEqual(paper.title.text, "A Title For The Test Paper")
        XCTAssertEqual(paper.translatableParagraphs().count, layout.units.count)
    }

    func testFindsAndCutsFigures() throws {
        let url = try Self.makePDF(figure: true), out = url.deletingPathExtension().appendingPathExtension("cut.pdf")
        defer { [url, out].forEach { try? FileManager.default.removeItem(at: $0) } }
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        let layout = LayoutExtractor.extract(document: pdf)
        let found = LayoutFigures.find(in: layout, pdf: pdf)
        XCTAssertEqual(found.map(\.label), ["Figure 4"])
        let f = try XCTUnwrap(found.first)
        // Both bars with a little room, without the paragraph above and the caption below.
        XCTAssertTrue(f.rect.contains(CGRect(x: 330, y: 380, width: 170, height: 120)), "\(f.rect)")
        XCTAssertTrue(CGRect(x: 320, y: 366, width: 190, height: 144).contains(f.rect), "\(f.rect)")
        let paper = LayoutExtractor.buildPaper(layout: layout, document: pdf, id: "t", sourceURL: url)
        let shown = PaperDocument(paper: paper, translation: Translation()).pictures(of: found).paper.figures
        XCTAssertEqual(shown.map(\.images), [["pdf1.pdf"]])
        XCTAssertTrue(shown.first?.caption?.text.contains("Two bars of different height") ?? false)

        try LayoutFigures.cut(f, from: pdf, to: out)
        let box = try XCTUnwrap(PDFDocument(url: out)?.page(at: 0)?.bounds(for: .mediaBox))
        XCTAssertEqual(box.width, f.rect.width, accuracy: 0.5)
        XCTAssertEqual(box.height, f.rect.height, accuracy: 0.5)
    }

    func testNoFiguresWithoutCaptions() throws {
        let url = try Self.makePDF()
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(LayoutFigures.find(in: LayoutExtractor.extract(document: pdf), pdf: pdf), [])
    }

    // MARK: Titles in small caps (ICLR style): capitals in two font sizes

    private func runs(_ pairs: [(CGFloat, String)]) -> [PDFImporter.FontRun] { pairs.map { .init(size: $0.0, text: $0.1) } }

    /// Sizes and texts as PDFKit reports them for real papers.
    func testSmallCapsTitles() {
        XCTAssertEqual(PDFImporter.titleGuess(runs: runs([
            (7.97, "000\n001\n"), (9.96, "Under review as a conference paper at ICLR 2027\n"),
            (17.22, "G"), (13.77, "RAPH "), (17.22, "R"), (13.77, "EPRESENTATIONS IN "), (17.22, "J-S"), (13.77, "PACE\n"),
            (9.96, "Anonymous authors\n"), (11.96, "A"), (9.56, "BSTRACT\n"),
        ])), "Graph Representations in J-Space")
        // Three lines: sizes drift between lines, a word is split, and the last line has no large letter.
        XCTAssertEqual(PDFImporter.titleGuess(runs: runs([
            (17.39, "A"), (13.91, "TTENTION "), (17.39, "H"), (13.91, "EAD A "), (17.39, "C"), (13.91, "OMPUTATIONAL\n"),
            (17.04, "U"), (13.63, "NIT"), (17.04, "? S"), (13.63, "HARED "), (17.04, "R"), (13.63, "EP"), (17.04, "-\n"),
            (13.77, "RESENTATIONS\n"), (9.96, "Anonymous authors\n"),
        ])), "Attention Head a Computational Unit? Shared Representations")
        // The arXiv stamp is larger than the title; acronyms stay in capitals; a footnote mark is left out.
        XCTAssertEqual(PDFImporter.titleGuess(runs: runs([
            (20, "arXiv:2612.00001v1 [cs.LG] 18 Dec 2026\n"), (17.22, "S"), (13.77, "TEERING "), (17.22, "LLM"), (13.77, "S WITH "),
            (17.22, "SAE"), (13.77, "S"), (9.96, "∗\n"), (9.96, "Some Author\n"),
        ])), "Steering LLMs with SAEs")
    }

    func testOrdinaryTitlesAreLeftAlone() {
        XCTAssertEqual(PDFImporter.titleGuess(runs: runs([
            (14.35, "Forget What Matters: Unlearning\nin LLMs\n"), (11.96, "FIRST AUTHOR\n"), (9.96, "A UNIVERSITY\n"),
        ])), "Forget What Matters: Unlearning in LLMs")
        // One size of capitals has nothing to restore.
        XCTAssertEqual(PDFImporter.titleGuess(runs: runs([(17.2, "ATTENTION IS ALL YOU NEED\n"), (10, "Some Author\n")])), "ATTENTION IS ALL YOU NEED")
    }

    /// Both PDF import modes on a real page: the title keeps every letter and is not translated twice.
    func testSmallCapsTitleFromPDF() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("smallcaps-\(UUID().uuidString).pdf")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smallcaps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: dir) }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try XCTUnwrap(CGDataConsumer(url: url as CFURL).flatMap { CGContext(consumer: $0, mediaBox: &box, nil) })
        ctx.beginPDFPage(nil)
        func line(_ parts: [(CGFloat, String)], y: CGFloat) {
            let text = NSMutableAttributedString()
            for (size, part) in parts {
                text.append(NSAttributedString(string: part, attributes: [kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName("TimesNewRomanPSMT" as CFString, size, nil)]))
            }
            ctx.textPosition = CGPoint(x: 108, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        }
        line([(17.2, "R"), (13.8, "OUTING "), (17.2, "B"), (13.8, "ETWEEN "), (17.2, "H"), (13.8, "ARM "), (17.2, "D"), (13.8, "ETEC"), (17.2, "-")], y: 700)
        line([(13.8, "TION AND "), (17.2, "R"), (13.8, "EFUSAL")], y: 680)
        let words = Self.paragraphs[0].split(separator: " ")
        for (i, start) in stride(from: 0, to: words.count, by: 12).enumerated() {
            line([(10, words[start..<min(start + 12, words.count)].joined(separator: " "))], y: 600 - CGFloat(i) * 12)
        }
        ctx.endPDFPage()
        ctx.closePDF()

        let title = "Routing Between Harm Detection and Refusal"
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(try PDFImporter.parse(document: pdf, id: "t", sourceURL: url).title.text, title)

        let (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        XCTAssertEqual(doc.paper.title.text, title)
        XCTAssertTrue(layout.units.contains { $0.paragraphID == doc.paper.title.id }, "the title is the title block of the page, not a copy of it")
        XCTAssertEqual(doc.paper.translatableParagraphs().count, layout.units.count)
    }

    func testRenderTranslatedPDFAndIndex() throws {
        let url = try Self.makePDF()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("layout-render-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: dir) }
        let (doc0, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        var doc = doc0
        // Fake Korean for every paragraph: one translated sentence per source sentence.
        for p in doc.paper.translatableParagraphs() {
            let sentences = p.sentences.map { TranslatedSentence(src: [$0.id], ko: "한국어 번역 문장입니다 " + String($0.text.prefix(40))) }
            doc.translation.paragraphs[p.id] = TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .done,
                                                                   alignment: .sentence, sentences: sentences, provider: "test", model: nil,
                                                                   promptVersion: TranslationPrompt.version)
        }
        let result = try TranslatedPDFRenderer.render(document: doc, layout: layout, pdfURL: dir.appendingPathComponent("paper.pdf"), directory: dir)
        XCTAssertEqual(result.pages, 1)
        XCTAssertEqual(result.rendered.count, layout.units.count)
        let out = try XCTUnwrap(PDFDocument(url: dir.appendingPathComponent(TranslatedPDFRenderer.pdfFileName)))
        XCTAssertEqual(out.pageCount, 1)
        XCTAssertTrue(out.page(at: 0)?.string?.contains("한국어 번역 문장입니다") == true)

        let index = try LayoutRenderIndex.load(from: dir)
        let sentenceCount = doc.paper.translatableParagraphs().reduce(0) { $0 + $1.sentences.count }
        XCTAssertEqual(index.sources.count, sentenceCount)
        XCTAssertEqual(index.targets.count, sentenceCount)
        XCTAssertTrue(index.sources.allSatisfy { !$0.approximate }, "every source sentence located")
        // A click on the first target rectangle maps back to its source sentence.
        let target = try XCTUnwrap(index.targets.first { $0.paragraphID == "p1" })
        let r = try XCTUnwrap(target.rects.first)
        let hit = try XCTUnwrap(index.target(at: CGPoint(x: r.rect.midX, y: r.rect.midY), page: 0))
        XCTAssertEqual(index.sourceIDs(for: hit), target.src)
        let source = try XCTUnwrap(index.sources.first { $0.id == target.src[0] })
        let sr = try XCTUnwrap(source.rects.first)
        let back = try XCTUnwrap(index.source(at: CGPoint(x: sr.rect.midX, y: sr.rect.midY), page: 0))
        XCTAssertEqual(back.id, source.id)
        XCTAssertEqual(index.translationStamp, doc.translationStamp)
    }

    /// A newer version finds other paragraphs in the same PDF. What it finds as before keeps its translation and its formulas, under its new number.
    func testReadingAgainKeepsTranslations() throws {
        let url = try Self.makePDF()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("layout-again-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: dir) }
        let (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        XCTAssertGreaterThan(doc.paper.translatableParagraphs().count, 4)

        // An older version gave other numbers, and lost the end of one paragraph. The formulas of another one are repaired.
        func number(_ id: String) -> String { "p" + String(100 + Int(id.dropFirst())!) }
        func older(_ p: Paragraph) -> Paragraph {
            var texts = p.sentences.map(\.text)
            if p.text.hasPrefix("Recent work") { texts.removeLast() }
            if p.text.hasPrefix("Existing unlearning") { texts[0] += " ⟦m7⟧" }
            return Paragraph(id: number(p.id), sentences: texts.enumerated().map { Sentence(id: "\(number(p.id))-s\($0.offset + 1)", text: $0.element) }, sourceId: p.sourceId)
        }
        var old = doc, oldLayout = layout
        old.paper.title = older(doc.paper.title)
        old.paper.sections[0].blocks = doc.paper.sections[0].blocks.flatMap(\.paragraphs).map { .paragraph(older($0)) }
        old.paper.inlineMath = ["m7": "x^2"]
        old.paper.meta.restoredMath = old.paper.translatableParagraphs().filter { $0.text.contains("⟦m7⟧") }.map(\.id)
        for p in old.paper.translatableParagraphs() {
            old.translation.paragraphs[p.id] = TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .done, alignment: .sentence,
                                                                   sentences: p.sentences.map { TranslatedSentence(src: [$0.id], ko: "번역 " + $0.text) }, provider: "test", model: nil, promptVersion: TranslationPrompt.version)
        }
        for i in oldLayout.units.indices {
            oldLayout.units[i].paragraphID = number(oldLayout.units[i].paragraphID)
            let blocks = oldLayout.blocks.indices.filter { oldLayout.units[i].blockIDs.contains(oldLayout.blocks[$0].id) }
            if let b = blocks.last, oldLayout.blocks[blocks[0]].text.hasPrefix("Recent work") { oldLayout.blocks[b].text = String(oldLayout.blocks[b].text.dropLast(20)) }
        }
        try old.save(to: dir)
        try oldLayout.save(to: dir)

        let again = try LayoutExtractor.importPaper(pdfURL: dir.appendingPathComponent("paper.pdf"), into: dir).0
        XCTAssertEqual(again.paper.translatableParagraphs().map(\.id), doc.paper.translatableParagraphs().map(\.id))
        XCTAssertEqual(again.paper.meta.sourceURL, doc.paper.meta.sourceURL)
        XCTAssertEqual(again.pendingParagraphs(promptVersion: TranslationPrompt.version).map { String($0.text.prefix(11)) }, ["Recent work"])
        for p in again.paper.translatableParagraphs() where !p.text.hasPrefix("Recent work") {
            let t = try XCTUnwrap(again.translation.paragraphs[p.id])
            XCTAssertEqual(t.sentences.map(\.ko), p.sentences.map { "번역 " + $0.text })
            XCTAssertEqual(t.sentences.map(\.src), p.sentences.map { [$0.id] })
        }
        let repaired = try XCTUnwrap(again.paper.translatableParagraphs().first { $0.text.contains("⟦m7⟧") })
        XCTAssertEqual(again.paper.meta.restoredMath, [repaired.id])
        XCTAssertEqual(again.paper.inlineMath, ["m7": "x^2"])
    }

    /// A heading of one line that got longer takes the room beside it instead of shrinking or breaking.
    func testLongHeadingsUseTheirColumn() throws {
        let url = try Self.makePDF()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("layout-heading-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: dir) }
        var (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        doc.translation = Translation(targetLanguage: "de")
        let texts = ["1 Introduction": "1 Einleitung und Zusammenfassung", "A Title For The Test Paper": "Ein deutlich längerer Titel für den Artikel dieses Tests"]
        for p in doc.paper.translatableParagraphs() {
            guard let text = texts[p.text] else { continue }
            doc.translation.paragraphs[p.id] = TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .done, alignment: .sentence,
                                                                   sentences: [TranslatedSentence(src: p.sentences.map(\.id), ko: text)], provider: "test", model: nil, promptVersion: "t")
        }
        XCTAssertEqual(doc.translation.paragraphs.count, 2)
        _ = try TranslatedPDFRenderer.render(document: doc, layout: layout, pdfURL: dir.appendingPathComponent("paper.pdf"), directory: dir)
        let index = try LayoutRenderIndex.load(from: dir)
        for t in index.targets {
            XCTAssertEqual(t.rects.count, 1, "one line")
            XCTAssertEqual(index.units[t.paragraphID]?.scale, TranslatedPDFRenderer.Options().initialScale)
            let r = t.rects[0].rect
            XCTAssertGreaterThanOrEqual(r.minX, 70); XCTAssertLessThanOrEqual(r.maxX, 542)
        }
        // The one in the left column stays out of the right one, which begins at 310.
        let heading = try XCTUnwrap(index.targets.first { t in doc.paper.translatableParagraphs().first { $0.id == t.paragraphID }?.text == "1 Introduction" })
        XCTAssertLessThan(heading.rects[0].rect.maxX, 306)
    }

    /// Memos on exactly the selected words, in both PDFs.
    func testSelectedWordsInBothPDFs() throws {
        let url = try Self.makePDF()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("layout-words-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: dir) }
        var (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        for p in doc.paper.translatableParagraphs() {
            let sentences = p.sentences.enumerated().map { TranslatedSentence(src: [$0.element.id], ko: "문장 \($0.offset + 1)은 여러 줄에 걸치도록 길게 쓴 한국어 번역이며 같은 말이 다시 나온다.") }
            doc.translation.paragraphs[p.id] = TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .done,
                                                                   alignment: .sentence, sentences: sentences, provider: "test", model: nil,
                                                                   promptVersion: TranslationPrompt.version)
        }
        _ = try TranslatedPDFRenderer.render(document: doc, layout: layout, pdfURL: dir.appendingPathComponent("paper.pdf"), directory: dir)
        let index = try LayoutRenderIndex.load(from: dir)
        XCTAssertTrue(index.knowsWords)
        XCTAssertLessThan(index.units.values.filter(\.overflow).count, 2)
        for t in index.targets {
            let lines = try XCTUnwrap(t.lines)
            XCTAssertEqual(lines.count, t.rects.count)
            for (line, place) in zip(lines, t.rects) {
                XCTAssertEqual(line.x.count, line.text.count + 1)
                XCTAssertEqual(line.x, line.x.sorted())
                XCTAssertGreaterThan(line.x[0], place.x - 2); XCTAssertLessThan(line.x.last ?? .infinity, place.x + place.w + 2)
            }
            let drawn = NotePiece.key(lines.map(\.text).joined()), whole = NotePiece.key(doc.translation.paragraphs[t.paragraphID]!.sentences[t.index].ko)
            // The title has one line only: what does not fit is not drawn.
            if index.units[t.paragraphID]?.overflow == true { XCTAssertTrue(whole.starts(with: drawn)) } else { XCTAssertEqual(drawn, whole) }
        }

        // A drag over "한국어 번역" of the second sentence of a paragraph, though the first has the same words.
        let t = try XCTUnwrap(index.targets.first { $0.paragraphID == "p2" && $0.index == 1 } ?? index.targets.first { $0.index == 1 }), id = t.paragraphID
        let l = try XCTUnwrap(t.lines?.firstIndex { $0.text.contains("한국어") }), line = t.lines![l]
        let start = line.text.distance(from: line.text.startIndex, to: line.text.range(of: "한국어")!.lowerBound)
        let y = t.rects[l].y + t.rects[l].h / 2, page = t.rects[l].page
        let from = CGPoint(x: line.x[start] + 0.5, y: y), to = CGPoint(x: line.x[start + 3] + 0.5, y: y)
        for (a, b) in [(from, to), (to, from)] {
            let picked = index.selection(from: (page, a), to: (page, b))
            XCTAssertEqual(picked.pieces.map(\.text), ["한국어"])
            XCTAssertEqual(picked.pieces.first?.paragraphID, id)
            XCTAssertEqual(picked.pieces.first?.side, .ko)
            XCTAssertEqual(picked.sentenceIDs, t.src)
            let places = index.places(of: try XCTUnwrap(picked.pieces.first))
            XCTAssertEqual(places.count, 1)
            XCTAssertEqual(places[0].x, line.x[start], accuracy: 0.01)
            XCTAssertEqual(places[0].w, line.x[start + 3] - line.x[start], accuracy: 0.01)
        }
        XCTAssertEqual(index.selection(from: (page, from), to: (page, from)).pieces, [], "a click is not a selection")
        XCTAssertEqual(index.places(of: NotePiece(paragraphID: id, side: .ko, text: "없는 말")), [])

        // The original: words over a line break.
        let original = try XCTUnwrap(PDFDocument(url: url)), words = PDFWords(original)
        let found = try XCTUnwrap(original.findString("retain set, where", withOptions: []).first ?? original.findString("typically define", withOptions: []).first)
        let pieces = words.pieces(of: found, in: index)
        XCTAssertEqual(pieces.count, 1)
        XCTAssertEqual(pieces.first?.side, .src)
        XCTAssertEqual(pieces.first.map { String(NotePiece.key($0.text)) }, String(NotePiece.key(found.string ?? "")))
        let rects = words.places(of: try XCTUnwrap(pieces.first), in: index)
        XCTAssertFalse(rects.isEmpty)
        let bounds = found.bounds(for: original.page(at: 0)!)
        XCTAssertTrue(rects.allSatisfy { bounds.insetBy(dx: -2, dy: -3).contains($0.rect) })
        XCTAssertEqual(words.places(of: NotePiece(paragraphID: "nowhere", side: .src, text: "retain set"), in: index), [])

        // A PDF from before 0.0.6 has no words: it is written again.
        var older = index
        for i in older.targets.indices { older.targets[i].lines = nil }
        XCTAssertFalse(older.knowsWords)
        XCTAssertEqual(older.selection(from: (page, from), to: (page, to)).pieces, [])
    }
}
