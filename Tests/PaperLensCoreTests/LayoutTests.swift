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

    static func makePDF() throws -> URL {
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
}
