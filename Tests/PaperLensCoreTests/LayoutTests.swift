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

    // MARK: Appendices, page heads, more figures

    private func block(_ text: String, size: Double = 10, bold: Bool = false) -> LayoutBlock {
        let rect = CGRect(x: 72, y: 400, width: 400, height: 10)
        let line = LayoutLine(rect: rect, text: text, location: 0, length: text.utf16.count, fontSize: size, bold: bold)
        return LayoutBlock(id: text, page: 1, rect: rect, lines: [line], role: .body, translate: true, fontSize: size, linePitch: 12, centered: false, bold: bold, text: text)
    }

    func testAppendixEndsTheBibliography() {
        func translatesAfter(_ heading: LayoutBlock) -> Bool {
            var blocks = [block("References"), block("Ashish Vaswani, Noam Shazeer, and Niki Parmar. Attention is all you need. In NeurIPS, 2017."), heading,
                          block("The model keeps the sum of both numbers as a rotation and reads it off again in its last layer.")]
            LayoutExtractor.classify(&blocks, bodyFontSize: 10)
            XCTAssertEqual(blocks[1].role, .reference)
            return blocks[3].translate
        }
        // Small capitals come with the size of the small ones, below that of the text.
        for text in ["A MATHEMATICAL STRUCTURE OF THE TRANSFORMER", "B.1 SETUP", "6 APPENDIX"] { XCTAssertTrue(translatesAfter(block(text, size: 9.5)), text) }
        XCTAssertTrue(translatesAfter(block("C Proofs", bold: true)))
        XCTAssertTrue(translatesAfter(block("Further Results", size: 12)))
        for text in ["A. VASWANI, N. SHAZEER, AND N. PARMAR.", "A Mathematical Framework for Transformer Circuits.", "K V", "NEURIPS"] { XCTAssertFalse(translatesAfter(block(text, size: 9.5)), text) }
        // Lines with an address can be larger than the text (Gemma, DeepSeek-R1).
        for text in ["programs. 2018. URL http://github.com/google/jax.", "Learning Representations, 2023. URL", "Workshop on Mechanistic Interpretabil-", "MODEL_CARD.md."] {
            XCTAssertFalse(translatesAfter(block(text, size: 12)), text)
        }
        XCTAssertTrue(translatesAfter(block("C. Using them to produce a kernel den-", size: 12)))
    }

    private static func set(_ text: String, _ size: CGFloat, _ rect: CGRect, font: String = "TimesNewRomanPSMT", in ctx: CGContext) {
        let attr = NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName(font as CFString, size, nil)])
        ctx.textMatrix = .identity
        CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attr), CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil), ctx)
    }

    /// Pages of one column. `draw` gets the number of the page and sets text of a size into a rectangle.
    private static func makePages(_ count: Int, _ draw: (Int, CGContext, (String, CGFloat, CGRect) -> Void) -> Void) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("layout-pages-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try XCTUnwrap(CGDataConsumer(url: url as CFURL).flatMap { CGContext(consumer: $0, mediaBox: &box, nil) })
        for n in 0..<count {
            ctx.beginPDFPage(nil)
            draw(n, ctx) { set($0, $1, $2, in: ctx) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    func testPageHeadsStayOutOfTheText() throws {
        let words = Self.paragraphs[0].split(separator: " "), half = words.count / 2, head = "Published as a conference paper at TEST 2026"
        let url = try Self.makePages(3) { n, _, text in
            text(head, 10, CGRect(x: 72, y: 748, width: 468, height: 14))
            // One sentence goes on from page to page.
            text(n == 0 ? words[..<half].joined(separator: " ") : n == 1 ? words[half...].joined(separator: " ") : Self.paragraphs[1], 10, CGRect(x: 72, y: 600, width: 468, height: 120))
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try XCTUnwrap(PDFDocument(url: url)), layout = LayoutExtractor.extract(document: pdf)
        XCTAssertEqual(layout.blocks.filter { $0.text == head }.map(\.translate), [false, false, false])
        XCTAssertEqual(layout.units.map(\.blockIDs.count), [2, 1])
        let paper = LayoutExtractor.buildPaper(layout: layout, document: pdf, id: "t", sourceURL: url)
        XCTAssertFalse(paper.translatableParagraphs().contains { $0.id != paper.title.id && $0.text.contains("Published as") })
    }

    /// ICML puts the title of the paper on every page but the first, where it is the title.
    func testTitleIsNoPageHead() throws {
        let title = "The Hypothesis of This Test"
        let url = try Self.makePages(4) { n, _, text in
            text(title, n == 0 ? 14 : 9, CGRect(x: 72, y: n == 0 ? 680 : 748, width: 468, height: 20))
            text(Self.paragraphs[n % 3], 10, CGRect(x: 72, y: 560, width: 468, height: 80))
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let heads = LayoutExtractor.extract(document: try XCTUnwrap(PDFDocument(url: url))).blocks.filter { $0.text == title }
        XCTAssertEqual(heads.map(\.translate), [true, false, false, false])
    }

    /// A paragraph runs over two pages, its translation is done on the first: nothing of the English is left on the second.
    func testShortTranslationsCoverTheWholeParagraph() throws {
        let words = Self.paragraphs[0].split(separator: " "), half = words.count / 2, place = CGRect(x: 72, y: 600, width: 468, height: 120)
        let url = try Self.makePages(2) { n, _, text in text((n == 0 ? words[..<half] : words[half...]).joined(separator: " "), 10, place) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("layout-short-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: dir) }
        var (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        XCTAssertEqual(layout.units.map(\.blockIDs.count), [2])
        let p = try XCTUnwrap(doc.paper.translatableParagraphs().last)
        doc.translation.paragraphs[p.id] = TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .done, alignment: .sentence,
                                                               sentences: [TranslatedSentence(src: p.sentences.map(\.id), ko: "짧은 번역이다.")], provider: "test", model: nil, promptVersion: "t")
        _ = try TranslatedPDFRenderer.render(document: doc, layout: layout, pdfURL: dir.appendingPathComponent("paper.pdf"), directory: dir)
        let out = try XCTUnwrap(PDFDocument(url: dir.appendingPathComponent(TranslatedPDFRenderer.pdfFileName)))
        func ink(_ page: Int) throws -> Int {
            let c = try XCTUnwrap(CGContext(data: nil, width: 612, height: 792, bitsPerComponent: 8, bytesPerRow: 612, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 612, height: 792))
            try XCTUnwrap(out.page(at: page)).draw(with: .mediaBox, to: c)
            return UnsafeBufferPointer(start: try XCTUnwrap(c.data).assumingMemoryBound(to: UInt8.self), count: 612 * 792).count { $0 < 200 }
        }
        XCTAssertGreaterThan(try ink(0), 20)
        XCTAssertEqual(try ink(1), 0)
    }

    /// The space after the number of a large heading is no gap between two cells.
    func testNumberedHeadingsAreNoTableRows() throws {
        let url = try Self.makePages(1) { _, _, text in
            text("4", 14.4, CGRect(x: 72, y: 700, width: 20, height: 20))
            text("Evaluation", 14.4, CGRect(x: 94.4, y: 700, width: 200, height: 20))
            text(Self.paragraphs[0], 10, CGRect(x: 72, y: 600, width: 468, height: 90))
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let heading = try XCTUnwrap(LayoutExtractor.extract(document: try XCTUnwrap(PDFDocument(url: url))).blocks.first { $0.text.hasSuffix("Evaluation") })
        XCTAssertEqual(heading.role, .heading)
        XCTAssertTrue(heading.translate)
    }

    func testLongCaptions() {
        let long = Array(repeating: "word", count: 170).joined(separator: " ")
        XCTAssertNotNil(PDFFigureExtractor.captionInfo("Figure 1: " + long))
        XCTAssertNil(PDFFigureExtractor.captionInfo("Figure 1. " + long), "may be the rest of a paragraph")
        XCTAssertNotNil(PDFFigureExtractor.captionInfo("Figure 1. A short one"))
    }

    /// Nothing but the rule of the page head above it, a number on its axis at the edge of the column, text beside another one.
    func testFiguresAtTheTopAndBesideText() throws {
        let bars = [CGRect(x: 110, y: 560, width: 60, height: 150), CGRect(x: 300, y: 560, width: 60, height: 90)], small = CGRect(x: 340, y: 330, width: 150, height: 90)
        let url = try Self.makePages(1) { _, ctx, text in
            ctx.fill([CGRect(x: 72, y: 745, width: 468, height: 0.5)] + bars + [small])
            text("100", 8, CGRect(x: 74, y: 698, width: 20, height: 12))
            text("Figure 1: Two bars, explained in a caption that is about as wide as the whole column of the page it stands on.", 10, CGRect(x: 72, y: 520, width: 468, height: 26))
            text(Self.paragraphs.joined(separator: " "), 10, CGRect(x: 72, y: 250, width: 230, height: 190))
            text("Figure 2: A box beside the text.", 10, CGRect(x: 340, y: 300, width: 200, height: 14))
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try XCTUnwrap(PDFDocument(url: url)), layout = LayoutExtractor.extract(document: pdf), found = LayoutFigures.find(in: layout, pdf: pdf)
        XCTAssertEqual(found.map(\.label), ["Figure 1", "Figure 2"])
        XCTAssertEqual(layout.blocks.first { $0.text.hasPrefix("Large language models") }?.translate, true, "text beside a figure is no part of it")
        let top = try XCTUnwrap(found.first).rect, beside = try XCTUnwrap(found.last).rect
        XCTAssertTrue(bars.allSatisfy(top.contains) && top.minX < 80 && top.maxY < 740 && top.minY > 545, "\(top)")
        XCTAssertTrue(beside.contains(small) && beside.minX > 302 && beside.maxY < 440, "\(beside)")
    }

    // MARK: Captions of all kinds, text around tables, figures of all shapes

    /// DeepSeek and DeepMind write "Figure 1 | ...", long papers "Figure 2.1", appendices "Figure D.1".
    func testCaptionForms() {
        for (text, number) in ["Figure 1 |Top1 accuracy of open models": "1", "Figure 2.1: The four methods": "2.1", "Figure D.1. The network": "D.1", "Table S3 | Names": "S3", "FIG. 4. Search results": "4", "Table A: Notation": "A"] {
            XCTAssertEqual(PDFFigureExtractor.captionInfo(text)?.1, number, text)
        }
        for text in ["Figure 3.2 shows the result.", "Figure 4 shows it.", "Figure 5", "Figures 1 and 2: both"] { XCTAssertNil(PDFFigureExtractor.captionInfo(text), text) }

        let long = "Figure 1. " + Array(repeating: "word", count: 170).joined(separator: " ")
        var blocks = [block(long, size: 9), block(long, size: 10)]
        LayoutExtractor.classify(&blocks, bodyFontSize: 10)
        XCTAssertEqual(blocks.map(\.role), [.caption, .body], "in smaller letters it is no paragraph")
    }

    func testCaptionsBetweenTheReferences() {
        var blocks = [block("References"), block("Ashish Vaswani, Noam Shazeer, and Niki Parmar. Attention is all you need. In NeurIPS, 2017."),
                      block("Figure 3: The attention of one head in the last layer."), block("Oriol Vinyals and Quoc Le. A neural conversational model. In ICML, 2015.")]
        LayoutExtractor.classify(&blocks, bodyFontSize: 10)
        XCTAssertEqual(blocks.map(\.role), [.heading, .reference, .caption, .reference])
        XCTAssertTrue(blocks[2].translate)
    }

    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> LayoutExtractor.RawLine {
        .init(rect: CGRect(x: x, y: y, width: width, height: 9), text: text, location: 0, length: 0, fontSize: 10, bold: false, tabular: false, vertical: false)
    }

    /// The caption of a real paper as PDFKit gives it: two columns of words where there is one line.
    func testTornLines() {
        let torn = [line("Figure 2:", 108, 565, 37), line("better).", 108, 554, 28), line("FIDs", 153, 565, 20), line("on CIFAR-10 with other settings (lower is", 176, 565, 328)]
        XCTAssertEqual(LayoutExtractor.inRows(torn).map(\.text), ["Figure 2:", "FIDs", "on CIFAR-10 with other settings (lower is", "better)."])
        // Columns stand further apart than words.
        let columns = [line("a line of the left column", 108, 565, 190), line("and the next one", 108, 554, 190), line("a line of the right column", 306, 565, 190), line("and the next one", 306, 554, 190)]
        XCTAssertEqual(LayoutExtractor.inRows(columns).map(\.rect), columns.map(\.rect))
    }

    func testCaptionsBelowTheWordsOfTheirFigure() {
        func texts(_ lines: [LayoutExtractor.RawLine]) -> [String] {
            var id = 0
            return LayoutExtractor.blocks(from: lines, page: 0, box: CGRect(x: 0, y: 0, width: 612, height: 792), columns: [CGRect(x: 108, y: 72, width: 396, height: 650)], nextID: &id).map(\.text)
        }
        XCTAssertEqual(texts([line("(b) Regression", 343, 600, 92), line("Figure 2: Precision and recall of both measures, which", 108, 588, 396), line("capture the accuracy.", 108, 577, 90)]),
                       ["(b) Regression", "Figure 2: Precision and recall of both measures, which capture the accuracy."])
        XCTAssertEqual(texts([line("sees every pair of numbers at least once. We report the results in", 108, 600, 396), line("Figure 29. The model does not generalize.", 108, 589, 200)]).count, 1, "one paragraph")
    }

    /// The font of the Mamba paper: the box of a line ends at its small letters.
    func testFlatLines() {
        XCTAssertEqual(LayoutExtractor.full(CGRect(x: 72, y: 223, width: 490, height: 4.5), fontSize: 10), CGRect(x: 72, y: 221, width: 490, height: 9))
        XCTAssertEqual(LayoutExtractor.full(CGRect(x: 72, y: 223, width: 490, height: 8.9), fontSize: 10).height, 8.9)
    }

    /// Tables over both columns, one with its caption above and one with it below. The columns are half as wide: their text is no part of either.
    func testTextAroundWideTables() throws {
        for isAbove in [true, false] {
            let url = try Self.makePages(1) { _, _, text in
                text("Table 1: Both models on the test set of this paper, explained in a caption that runs over both of its columns.", 10, CGRect(x: 72, y: isAbove ? 700 : 630, width: 468, height: 26))
                for i in 0..<3 {
                    let y = (isAbove ? 672 : 700) - CGFloat(i) * 14
                    text(["Model", "The small one", "The large one"][i], 10, CGRect(x: 110, y: y, width: 90, height: 14))
                    for k in 0..<2 { text(["Accuracy", "\(91 + i).\(k)", "\(93 + i).\(k)"][i], 10, CGRect(x: 280 + CGFloat(k) * 120, y: y, width: 60, height: 14)) }
                }
                text("4.1 Settings", 10, CGRect(x: 72, y: 600, width: 200, height: 14))
                text(Self.paragraphs[0], 10, CGRect(x: 72, y: 500, width: 225, height: 94))
                text(Self.paragraphs[1], 10, CGRect(x: 72, y: 400, width: 225, height: 90))
                text(Self.paragraphs[2], 10, CGRect(x: 315, y: 500, width: 225, height: 110))
            }
            defer { try? FileManager.default.removeItem(at: url) }
            let blocks = LayoutExtractor.extract(document: try XCTUnwrap(PDFDocument(url: url))).blocks
            for start in ["4.1", "Large language", "Existing unlearning", "Recent work", "Table 1"] { XCTAssertEqual(blocks.first { $0.text.hasPrefix(start) }?.translate, true, "\(start) \(isAbove)") }
            XCTAssertFalse(blocks.contains { $0.text.contains("one") && $0.text.count < 40 && $0.translate }, "cells \(isAbove)")
        }
    }

    private func figures(on draw: (Int, CGContext, (String, CGFloat, CGRect) -> Void) -> Void) throws -> [LayoutFigure] {
        let url = try Self.makePages(1, draw)
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        return LayoutFigures.find(in: LayoutExtractor.extract(document: pdf), pdf: pdf)
    }
    private static let text = paragraphs.joined(separator: " ")

    func testFiguresSideBySideAndUnderATable() throws {
        let left = CGRect(x: 90, y: 480, width: 190, height: 110), right = CGRect(x: 330, y: 480, width: 190, height: 110)
        let found = try figures { _, ctx, text in
            // The caption of the table stands under it: what follows is not its table.
            for i in 0..<3 { for k in 0..<3 { text("\(i + k).5", 10, CGRect(x: 110 + CGFloat(k) * 150, y: 690 - CGFloat(i) * 14, width: 40, height: 14)) } }
            text("Table 1: Nine numbers.", 10, CGRect(x: 72, y: 640, width: 468, height: 14))
            ctx.fill([left, right])
            text("Figure 1: Churches. FID 7.9", 10, CGRect(x: 120, y: 455, width: 150, height: 14))
            text("Figure 2: Bedrooms. FID 4.9", 10, CGRect(x: 360, y: 455, width: 150, height: 14))
            text(Self.text, 10, CGRect(x: 72, y: 330, width: 468, height: 110))
        }
        guard found.map(\.label) == ["Figure 1", "Figure 2"] else { return XCTFail("\(found)") }
        XCTAssertTrue(found[0].rect.contains(left) && !found[0].rect.intersects(right) && found[0].rect.maxY < 635, "\(found[0].rect)")
        XCTAssertTrue(found[1].rect.contains(right) && !found[1].rect.intersects(left), "\(found[1].rect)")
    }

    /// Wider than the text; beside its caption; over captions of its parts that look like two paragraphs.
    func testFiguresOfOtherShapes() throws {
        let wide = CGRect(x: 30, y: 520, width: 552, height: 100), beside = CGRect(x: 80, y: 560, width: 290, height: 150), parts = [CGRect(x: 80, y: 600, width: 200, height: 90), CGRect(x: 330, y: 600, width: 200, height: 90)]
        var found = try figures { _, ctx, text in
            text(Self.text, 10, CGRect(x: 72, y: 640, width: 468, height: 100))
            ctx.fill(wide)
            text("Figure 1: A bar.", 10, CGRect(x: 260, y: 495, width: 150, height: 14))
            text(Self.text, 10, CGRect(x: 72, y: 380, width: 468, height: 100))
        }
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found.first?.rect.contains(wide) == true && found[0].rect.maxY < 640, "\(found)")

        found = try figures { _, ctx, text in
            ctx.fill(beside)
            text("Figure 2: The caption of this figure stands to the right of it and is as narrow as a column of a newspaper.", 10, CGRect(x: 390, y: 600, width: 150, height: 90))
            text(Self.text, 10, CGRect(x: 72, y: 440, width: 468, height: 100))
        }
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found.first?.rect.contains(beside) == true && found[0].rect.maxX < 390 && found[0].rect.minY > 540, "\(found)")

        found = try figures { _, ctx, text in
            ctx.fill(parts)
            for (k, p) in parts.enumerated() { text("(\(["a", "b"][k])) The accuracy of the reward models that were trained with one of the two ways to collect the data, over training sets of all sizes.", 10, CGRect(x: p.minX, y: 550, width: 200, height: 42)) }
            text("Figure 3: Outcomes and processes, compared over the amount of training.", 10, CGRect(x: 140, y: 525, width: 360, height: 14))
            text(Self.text, 10, CGRect(x: 72, y: 400, width: 468, height: 100))
        }
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(parts.allSatisfy { found.first?.rect.contains($0) == true }, "\(found)")
    }

    /// Code between two rules: its lines are no paragraph above the figure, and the first ones belong to it.
    func testCodeAsAFigure() throws {
        let code = ["def gated(x, W_gate, b_gate, W_mag, b_mag, W_dec, b_dec):", "    # The bias of the decoder comes off before the encoder, as usual,", "    # and goes on again at the end. Nothing here is normalized, and no", "    # gradient runs back through the decisions of the gate, as before.",
                    "    centered = x - b_dec", "    active = (centered @ W_gate + b_gate) > 0", "    return active * relu(centered @ W_mag + b_mag) @ W_dec + b_dec"]
        let found = try figures { _, ctx, text in
            text(Self.text, 10, CGRect(x: 72, y: 660, width: 468, height: 100))
            ctx.fill([CGRect(x: 72, y: 640, width: 468, height: 0.8), CGRect(x: 72, y: 540, width: 468, height: 0.8)])
            for (i, line) in code.enumerated() { Self.set(line, 10, CGRect(x: 76, y: 622 - CGFloat(i) * 12, width: 460, height: 14), font: "Courier", in: ctx) }
            text("Figure 1: The gated autoencoder.", 10, CGRect(x: 72, y: 512, width: 468, height: 14))
            text(Self.text, 10, CGRect(x: 72, y: 400, width: 468, height: 100))
        }
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found.first.map { $0.rect.maxY > 636 && $0.rect.maxY < 660 && $0.rect.minY < 542 } == true, "\(found)")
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

    // MARK: Equations

    /// A page of single lines. Those with a width are stretched to it, as in a justified paragraph.
    static func makePDF(lines: [(text: String, x: CGFloat, y: CGFloat, width: CGFloat?)], rules: [CGRect] = []) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("layout-lines-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: url as CFURL), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw NSError(domain: "test", code: 1) }
        ctx.beginPDFPage(nil)
        for l in lines {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: l.text, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName("TimesNewRomanPSMT" as CFString, 10, nil)]))
            ctx.textPosition = CGPoint(x: l.x, y: l.y)
            CTLineDraw(l.width.flatMap { CTLineCreateJustifiedLine(line, 1, Double($0)) } ?? line, ctx)
        }
        ctx.fill(rules)
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    /// Checks that these places of the first page look in the translated PDF as they did, with something else in every paragraph.
    private func assertKept(_ places: [CGRect], _ doc: PaperDocument, _ layout: LayoutModel, in dir: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        var translated = doc
        for p in doc.paper.translatableParagraphs() {
            translated.translation.paragraphs[p.id] = TranslatedParagraph(
                paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .done, alignment: .sentence,
                sentences: p.sentences.map { TranslatedSentence(src: [$0.id], ko: String(repeating: "번역한 문장이 여기에 들어간다. ", count: 3)) },
                provider: "test", model: nil, promptVersion: TranslationPrompt.version)
        }
        let pdf = dir.appendingPathComponent("paper.pdf")
        try TranslatedPDFRenderer.render(document: translated, layout: layout, pdfURL: pdf, directory: dir)
        let before = try XCTUnwrap(PDFDocument(url: pdf)?.page(at: 0).flatMap(TranslatedPDFRenderer.PageInk.init))
        let after = try XCTUnwrap(PDFDocument(url: dir.appendingPathComponent(TranslatedPDFRenderer.pdfFileName))?.page(at: 0).flatMap(TranslatedPDFRenderer.PageInk.init))
        func ink(_ page: TranslatedPDFRenderer.PageInk, _ r: CGRect) -> Int {
            var n = 0
            for y in Int(r.minY * 2)..<Int(r.maxY * 2) { for x in Int(r.minX * 2)..<Int(r.maxX * 2) where page.grey[(page.height - 1 - y) * page.width + x] < 128 { n += 1 } }
            return n
        }
        for place in places {
            let was = ink(before, place), now = ink(after, place)
            XCTAssertGreaterThan(was, 20, file: file, line: line)
            XCTAssertEqual(Double(now), Double(was), accuracy: 0.06 * Double(was), "\(place)", file: file, line: line)
        }
        XCTAssertNotEqual(ink(after, layout.blocks[0].rect), ink(before, layout.blocks[0].rect), file: file, line: line)
    }

    /// Two equations stand close under the text that leads to them, as one more line of it would; their numbers stand apart.
    static let equations: [(text: String, x: CGFloat, y: CGFloat, width: CGFloat?)] = [
        ("At every step the attention layer receives one input and produces one output, and it keeps a memory of keys", 72, 700, 468),
        ("and values that grows with the length of the sequence, held in two matrices as follows:", 72, 688, nil),
        ("q = WQx ;  k = WKx ;  v = WVx", 236, 675, nil), ("(7)", 528.4, 675, nil),
        ("K = [K, k] ;  V = [V, v]", 252, 662, nil), ("(8)", 528.4, 662, nil),
        ("where the three projections of the input are the trainable parameters of the model, and the brackets stand", 72, 648, 468),
        ("for putting a vector at the end of a matrix, so that the memory gets longer at every step.", 72, 636, nil),
        ("p(x) = N(x; m, s)", 270, 614, nil),
        ("The last equation has no number, and the text after it is a paragraph of its own that goes on for two lines", 72, 592, 468),
        ("and ends with a reference to the first of the equations above, which is the one that we call equation (7).", 72, 580, 468),
    ]

    func testEquationsAreNotText() throws {
        let url = try Self.makePDF(lines: Self.equations), dir = url.deletingPathExtension()
        defer { [url, dir].forEach { try? FileManager.default.removeItem(at: $0) } }
        let (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        let kept = layout.blocks.filter { !$0.translate }
        XCTAssertTrue(kept.allSatisfy { $0.role == .math }, "\(kept.map { "\($0.role) \($0.text)" })")
        XCTAssertEqual(kept.flatMap(\.lines).map { $0.text.filter { !$0.isWhitespace } }.sorted(),
                       ["(7)", "(8)", "K=[K,k];V=[V,v]", "p(x)=N(x;m,s)", "q=WQx;k=WKx;v=WVx"].sorted())
        // What leads to the equations stays in front of them; the reference at the end of the text stays in it.
        let texts = doc.paper.translatableParagraphs().map(\.text)
        XCTAssertTrue(texts.contains { $0.hasSuffix("held in two matrices as follows:") } && texts.contains { $0.hasPrefix("where the three projections") }, "\(texts)")
        XCTAssertTrue(texts.contains { $0.hasSuffix("the one that we call equation (7).") }, "\(texts)")

        try assertKept(kept.map(\.rect), doc, layout, in: dir)
    }

    /// The steps of an algorithm keep their lines; its title is translated. Only the rules tell a title from a sentence that begins like one.
    func testAlgorithmsKeepTheirSteps() throws {
        let wide = CGRect(x: 72, y: 0, width: 468, height: 0.8), left = CGRect(x: 72, y: 0, width: 228, height: 0.8), right = CGRect(x: 312, y: 0, width: 228, height: 0.8)
        let boxes = [(wide, [700, 673, 631]), (left, [600, 586, 545]), (right, [600, 586, 545])] as [(CGRect, [CGFloat])]
        let rules = boxes.flatMap { r, ys in ys.map { r.offsetBy(dx: 0, dy: $0) } }
        let url = try Self.makePDF(lines: [
            ("Algorithm 1 describes how the memory of the model is written, and the two next to each other below show how", 72, 740, 468),
            ("it is trained and how a sample is drawn from it.", 72, 728, nil),
            ("Algorithm 1 Writing one number after the other to the memory of the model, which we call Online. All of", 72, 690, 468),
            ("the operations are defined in the text.", 72, 678, nil),
            ("Require: the numbers that are to be kept in the memory", 72, 661, nil), ("1: for every number of the list do", 78, 649, nil), ("2: Add the number to the memory of the model", 78, 637, nil),
            ("Algorithm 2 Training", 72, 590, nil), ("1: Draw a batch of examples from the list", 78, 572, nil), ("2: Update the weights of the model", 78, 554, nil),
            ("Algorithm 3 Sampling", 312, 590, nil), ("1: Start from a number at random", 318, 572, nil), ("2: Return the last one of the numbers", 318, 554, nil),
            // Between two rules, as in the head of a table, but no box follows.
            ("Algorithm 4 has two rules only, so this line and the next one are text of the paper that is translated like", 72, 500, 468),
            ("any other paragraph of the same page.", 72, 480, nil),
        ], rules: rules + [wide.offsetBy(dx: 0, dy: 511), wide.offsetBy(dx: 0, dy: 494)]), dir = url.deletingPathExtension()
        defer { [url, dir].forEach { try? FileManager.default.removeItem(at: $0) } }
        let (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        let texts = doc.paper.translatableParagraphs().map(\.text)
        for title in ["Algorithm 1 Writing one number after the other to the memory of the model, which we call Online. All of the operations are defined in the text.", "Algorithm 2 Training", "Algorithm 3 Sampling"] {
            XCTAssertTrue(texts.contains(title), "\(title): \(texts)")
        }
        XCTAssertTrue(texts.contains { $0.hasPrefix("Algorithm 1 describes") && $0.hasSuffix("drawn from it.") } && texts.contains { $0.hasPrefix("Algorithm 4 has") }, "\(texts)")
        XCTAssertFalse(texts.contains { $0.contains("1:") || $0.contains("Require") }, "\(texts)")
        let steps = layout.blocks.filter { !$0.translate }
        XCTAssertEqual(steps.flatMap(\.lines).count, 7, "\(steps.flatMap(\.lines).map(\.text))")
        // A title may use the room up to its rules, and leaves them alone.
        for (title, box) in zip(layout.blocks.filter { $0.role == .caption }.sorted { ($0.rect.maxY, -$0.rect.minX) > ($1.rect.maxY, -$1.rect.minX) }, boxes) {
            XCTAssertEqual(title.rect.width, box.0.width, accuracy: 1)
            XCTAssertTrue(title.rect.maxY < box.1[0] && title.rect.minY > box.1[1] + 0.8, "\(title.rect)")
        }
        try assertKept(steps.map(\.rect) + rules.map { $0.insetBy(dx: 0, dy: -0.4) }, doc, layout, in: dir)
    }

    /// The cells of a table keep their words, and only running text in it is translated. A cell "References" is not where the bibliography begins.
    func testTablesKeepTheirCells() throws {
        let rules = [640, 622, 530].map { CGRect(x: 100, y: $0, width: 400, height: 0.8) }
        let url = try Self.makePDF(lines: [
            ("The table shows how long the training of both models takes and where they were described for the first time, and", 72, 712, 468), ("what they answer to a question.", 72, 700, nil),
            ("Table 1. The models of this paper.", 220, 652, nil),
            ("Method", 106, 628, nil), ("Training Time", 200, 628, nil), ("References", 420, 628, nil),
            ("Online memory", 106, 608, nil), ("four days", 200, 608, nil), ("another paper", 420, 608, nil),
            ("The answer of the model is a paragraph that somebody wants to read, although", 106, 588, 390), ("it stands in a table. It tells how the memory is written while the model reads", 106, 576, 390),
            ("one line after the other, what is kept of the first lines when the last ones are", 106, 564, 390), ("read, and why it is enough to keep a few of them for every page. Nobody would", 106, 552, 390),
            ("read it in another language than the rest of the page.", 106, 540, nil),
            ("After the table the text goes on as it did before, and none of it belongs to the bibliography of the paper, which", 72, 500, 468),
            ("comes much later. The table only had a cell with the same word in it, and it is one of the words that stand at the", 72, 488, 468), ("top of a column.", 72, 476, nil),
        ], rules: rules), dir = url.deletingPathExtension()
        defer { [url, dir].forEach { try? FileManager.default.removeItem(at: $0) } }
        let (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        let texts = doc.paper.translatableParagraphs().map(\.text), cells = layout.blocks.filter { $0.role == .table }
        for cell in ["Method", "Training Time", "References", "Online memory", "four days", "another paper"] { XCTAssertTrue(cells.contains { $0.text.contains(cell) } && !texts.contains(cell), "\(cell): \(texts)") }
        for text in ["Table 1.", "The answer of the model", "After the table"] { XCTAssertTrue(texts.contains { $0.hasPrefix(text) }, "\(text): \(texts)") }
        try assertKept(cells.map(\.rect) + rules.map { $0.insetBy(dx: 0, dy: -0.4) }, doc, layout, in: dir)

        // Two rules of the same width with a section between them belong to no table.
        var section = LayoutBlock(id: "b2", page: 0, rect: CGRect(x: 100, y: 600, width: 90, height: 10), lines: [], role: .body, translate: true, fontSize: 10, linePitch: 12, centered: false, bold: true, text: "3.3 Results")
        let title = LayoutBlock(id: "b1", page: 0, rect: CGRect(x: 220, y: 650, width: 150, height: 10), lines: [], role: .body, translate: true, fontSize: 10, linePitch: 12, centered: true, bold: false, text: "Table 1. The models of this paper.")
        func isCell(_ block: LayoutBlock) throws -> Bool {
            var blocks = [title, block]
            let page = try XCTUnwrap(PDFDocument(url: url)?.page(at: 0))
            LayoutTables.mark(&blocks) { TranslatedPDFRenderer.PageInk(page) }
            return blocks[1].role == .table
        }
        XCTAssertFalse(try isCell(section))
        for cell in ["Results", "0.4 M 0.9 M", Array(repeating: "Residual", count: 20).joined(separator: " ")] {
            section.text = cell
            XCTAssertTrue(try isCell(section), cell)
        }
    }

    /// A table with its title below it: the short sentence above the table is text of the paper, and a paragraph in a cell is translated,
    /// too. The names of several rows in one block are not.
    func testTheTextAboveATableAndInIt() throws {
        let rules = [660, 642, 540].map { CGRect(x: 100, y: $0, width: 420, height: 0.8) }
        let url = try Self.makePDF(lines: [
            ("The table shows what each part of the model does, and we found it by reading the lines on which the part is active. It", 72, 712, 468), ("holds for both models.", 72, 700, nil),
            ("We list our analysis of the most important parts in Table 4.", 72, 676, nil),
            ("Part", 106, 648, nil), ("Analysis", 190, 648, nil),
            ("Reader", 106, 628, nil), ("L31/N1290 the word that is followed by a year", 190, 628, nil), ("L28/N3343 the end of a name of a place", 190, 616, nil), ("L27/N3024 the first of the words in a list", 190, 604, nil),
            ("Memory", 106, 568, nil), ("Writes down what the model has read so far, and is active on names of", 190, 568, 320), ("people and on the words that stand for them in the next sentences.", 190, 556, nil),
            ("Table 4. Analysis of the parts of the model.", 200, 524, nil),
            ("After the table the text goes on as it did before, and says what it costs to run the model with all of its parts, which", 72, 490, 468), ("is less than one would think.", 72, 478, nil),
        ], rules: rules), dir = url.deletingPathExtension()
        defer { [url, dir].forEach { try? FileManager.default.removeItem(at: $0) } }
        let texts = try LayoutExtractor.importPaper(pdfURL: url, into: dir).0.paper.translatableParagraphs().map(\.text)
        for text in ["We list our analysis", "Writes down what", "Table 4.", "After the table"] { XCTAssertTrue(texts.contains { $0.hasPrefix(text) }, "\(text): \(texts)") }
        XCTAssertFalse(texts.contains { $0.contains("L31") || $0.contains("Memory") || $0 == "Analysis" }, "\(texts)")
    }

    /// Beside a small figure the lines of a paragraph are short. One box around all of them would lie over the figure, and the translation
    /// would paint it over.
    func testTextFlowsAroundAFigure() throws {
        let figure = CGRect(x: 330, y: 640, width: 200, height: 46), table = CGRect(x: 330, y: 520, width: 200, height: 46)
        let url = try Self.makePDF(lines: [
            ("The model keeps what it has read so far in a memory, and at every step it looks up the rows that are close to the", 72, 712, 468),
            ("one that comes next. How many of them it needs is not known before, so we let it choose the number on its own and", 72, 700, 468),
            ("show in the figure how that number grows with the", 72, 688, 240), ("length of the text. In the beginning a single row", 72, 676, 240),
            ("is enough, and later on it takes about ten of them.", 72, 664, 240), ("The same holds for a model that is twice as large,", 72, 652, 240),
            ("which needs fewer rows for a text of this length,", 72, 640, 240),
            ("although it could keep more of them. We come back to this in the next section, where we compare the two models and", 72, 628, 468),
            ("say what it costs to run them.", 72, 616, nil),
            // The first column of a table: labels, each as long as it is.
            ("learning rate", 72, 560, nil), ("learning rates", 72, 548, nil), ("number of rows that the model reads in one step", 72, 536, nil), ("size of the memory", 72, 524, nil),
        ], rules: [figure, table]), dir = url.deletingPathExtension()
        defer { [url, dir].forEach { try? FileManager.default.removeItem(at: $0) } }
        let (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        let around = layout.blocks.filter { $0.flow != nil }
        XCTAssertEqual(around.map(\.lines.count), [2, 5, 2], "\(layout.blocks.map(\.text))")
        XCTAssertFalse(around.contains { $0.rect.intersects(figure) })
        // It is translated as the one paragraph it is.
        XCTAssertEqual(layout.units.filter { $0.blockIDs.contains(around[0].id) }.map(\.blockIDs), [around.map(\.id)])
        try assertKept([figure, table], doc, layout, in: dir)
    }

    /// The box of a paragraph can end above a line of its own when an equation stands between its lines.
    func testALineOutsideOfItsBlock() throws {
        let url = try Self.makePDF(lines: [("The line of a paragraph above the equation.", 72, 700, nil), ("and the one below it.", 72, 660, nil)])
        defer { try? FileManager.default.removeItem(at: url) }
        func block(_ id: String, _ rect: CGRect, lines: [CGRect], _ role: LayoutBlock.Role) -> LayoutBlock {
            LayoutBlock(id: id, page: 0, rect: rect, lines: lines.map { LayoutLine(rect: $0, text: "", location: 0, length: 0, fontSize: 10, bold: false) }, role: role, translate: role == .body,
                        fontSize: 10, linePitch: 12, centered: false, bold: false, text: "")
        }
        let text = block("b1", CGRect(x: 72, y: 698, width: 468, height: 12), lines: [CGRect(x: 72, y: 698, width: 468, height: 12), CGRect(x: 72, y: 658, width: 468, height: 12)], .body)
        let equation = block("b2", CGRect(x: 72, y: 672, width: 468, height: 25), lines: [], .math)
        XCTAssertEqual(TranslatedPDFRenderer.apart([text, equation], in: try XCTUnwrap(PDFDocument(url: url))).map(\.rect), [text.rect, equation.rect])
    }

    /// The letters of a formula read as words when an index is taken for a letter of the text.
    func testWordsOfTheText() {
        XCTAssertEqual(LayoutExtractor.proseWords("where the so-called key is as wide as Eq. 7 says, (Dao, 2023)"), 10)
        XCTAssertEqual(LayoutExtractor.proseWords("qt = WQxt; kt = WKxt; log softmax(KQV) if x > 0"), 0)
        XCTAssertEqual(LayoutExtractor.proseWords("Ltotal = Lrecon + Laux"), 3)
        XCTAssertEqual(LayoutExtractor.proseWords("Ltotal = Lrecon + Laux", small: [1, 10, 19]), 0, "their indices are smaller")
    }

    /// A sum in the text leaves pieces above and below its line. They must not cut the paragraph: its halves would be printed over each other.
    func testASumInTheTextDoesNotCutIt() {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, size: CGFloat = 10) -> LayoutExtractor.RawLine {
            .init(rect: CGRect(x: x, y: y, width: width, height: height), text: text, location: -1, length: 0, fontSize: size, bold: false, tabular: false, vertical: false,
                  words: LayoutExtractor.proseWords(text))
        }
        // From a paper: "where, in the numerator, W is defined as W = sum of ... whose recurrent update function ...".
        let lines = [line("where, in the numerator, Wt is defined as Wt =", 71.6, 598.9, 235.6, 10.7), line("t", 307.2, 605.4, 3, 6.2, size: 7),
                     line("τ=1 vτ ⊗ϕ(kτ) ∈Rdout×dkey whose recurrent update", 307.2, 597.4, 232.8, 13.2),
                     line("function can be derived similarly to the equations above, and zt in the denominator has the following", 72, 585.6, 468, 12.6),
                     line("recurrent update equation with an initial value of zero.", 72, 575, 171, 9.8)]
        let column = CGRect(x: 72, y: 72, width: 468, height: 648)
        var id = 0
        let blocks = LayoutExtractor.blocks(from: lines, page: 0, box: CGRect(x: 0, y: 0, width: 612, height: 792), columns: [column], nextID: &id)
        XCTAssertEqual(blocks.map(\.lines.count), [5])
        // The last line is short: it stands below its row, but not below the last piece of it. From a paper as well.
        let short = [line("Equation (10) reveals that µθ must predict 1", 108, 592.8, 185.2, 13.3), line("√αt", 283.7, 591.3, 23.8, 17.1, size: 7), line("xt−", 307.6, 587.4, 19.5, 17.3),
                     line("√1−", 330.5, 586.3, 16.7, 17.4, size: 7), line("αt", 347.2, 590.7, 8, 7.5, size: 7), line("ϵ given xt. Since xt is available as", 356.9, 593.7, 147.1, 14.7),
                     line("input to the model, we may choose the parameterization", 108, 580.6, 223.3, 8.9)]
        XCTAssertEqual(LayoutExtractor.blocks(from: short, page: 0, box: CGRect(x: 0, y: 0, width: 612, height: 792), columns: [column], nextID: &id).map(\.lines.count), [7])
        // Two halves that lie over each other, with a piece of the formula between them.
        let cut = [[line("to compute the sample of the step before we take the mean", 108, 518, 396, 31)], [line("βt", 243, 528, 7, 8, size: 7)],
                   [line("where the noise is drawn anew. The complete procedure", 108, 499, 396, 39)], [line("The next paragraph of the text.", 108, 470, 200, 10)]]
        XCTAssertEqual(LayoutExtractor.joined(cut).map(\.count), [3, 1])
    }
}
