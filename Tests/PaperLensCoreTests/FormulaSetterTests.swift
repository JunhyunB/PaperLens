import XCTest
import PDFKit
@testable import PaperLensCore

final class FormulaSetterTests: XCTestCase {
    private func signs(_ latex: String) throws -> [(text: String, size: CGFloat, at: CGPoint)] {
        try XCTUnwrap(FormulaSetter.shared.pieces(of: latex)).flatMap(\.marks).compactMap {
            if case .sign(let text, _, let size, let at) = $0 { return (text, size, at) } else { return nil }
        }
    }

    private func shapes(_ latex: String) throws -> [CGRect] {
        try XCTUnwrap(FormulaSetter.shared.pieces(of: latex)).flatMap(\.marks).compactMap {
            if case .shape(let path) = $0 { return path.boundingBoxOfPath } else { return nil }
        }
    }

    /// The widths are those of KaTeX in a web page, one for each part that a line may end after.
    func testAsWideAsInTheReader() throws {
        let measured: [String: [CGFloat]] = [
            "W_t = V_t K_t^{\\top} \\in \\mathbb{R}^{d_{\\text{out}} \\times d_{\\text{key}}}": [2.580, 3.624, 3.617],
            "\\frac{1}{2}||W^{\\top}v_t||_2^2": [4.567],
            "1/\\sqrt{d_{key}}": [3.651],
            "\\mathrm{softmax}(K_t^{\\top} q_t) \\in \\mathbb{R}^{t}": [7.715, 1.025],
            "\\hat{y}": [0.526],
        ]
        for (latex, widths) in measured {
            let pieces = try XCTUnwrap(FormulaSetter.shared.pieces(of: latex), latex)
            XCTAssertEqual(pieces.count, widths.count, latex)
            for (piece, width) in zip(pieces, widths) { XCTAssertEqual(piece.width, width, accuracy: 0.005, latex) }
        }
    }

    func testIndicesFractionsAndRoots() throws {
        let matrix = try signs("W^{R}_{t}")
        XCTAssertEqual(matrix.map(\.text), ["W", "t", "R"])
        XCTAssertEqual(matrix.map(\.size), [1, 0.7, 0.7])
        XCTAssertEqual(matrix[0].at, .zero)
        XCTAssertLessThan(matrix[1].at.y, -0.2); XCTAssertGreaterThan(matrix[2].at.y, 0.3)
        XCTAssertLessThan(matrix[1].at.x, matrix[2].at.x, "W leans to the right: the lower index stands closer to it")

        let half = try signs("\\frac{a}{bcd}"), line = try XCTUnwrap(shapes("\\frac{a}{bcd}").first)
        let a = try XCTUnwrap(half.first { $0.text == "a" }), b = try XCTUnwrap(half.first { $0.text == "b" })
        XCTAssertGreaterThan(a.at.y, line.maxY); XCTAssertLessThan(b.at.y, line.minY)
        XCTAssertGreaterThan(a.at.x, b.at.x, "in the middle above the line"); XCTAssertEqual(line.minX, b.at.x, accuracy: 0.01)

        // The line over a root ends with what stands under it.
        let root = try XCTUnwrap(shapes("\\sqrt{x}").first), piece = try XCTUnwrap(FormulaSetter.shared.pieces(of: "\\sqrt{x}")?.first)
        XCTAssertEqual(root.maxX, piece.width, accuracy: 0.01)
        XCTAssertGreaterThan(root.maxY, 0.7)
    }

    func testUnknownCommandsAreNotGuessed() {
        XCTAssertNil(FormulaSetter.shared.pieces(of: "\\nicefrac{1}{2}"))
        XCTAssertNil(FormulaSetter.shared.pieces(of: "\\frac{1}{"))
        XCTAssertNil(FormulaSetter.shared.pieces(of: "\\boxed{x}"))
        XCTAssertNotNil(FormulaSetter.shared.pieces(of: "x"), "and the next one is set all the same")
    }

    private func translated(_ ko: String, _ math: [String: String], check: (PDFPage, LayoutRenderIndex, String) throws -> Void) throws {
        let url = try LayoutTests.makePDF()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("formula-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: dir) }
        var (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        doc.paper.inlineMath = math
        let p = try XCTUnwrap(doc.paper.translatableParagraphs().first { $0.text.hasPrefix("Large language") })
        doc.translation.paragraphs[p.id] = TranslatedParagraph(paragraphId: p.id, sourceHash: Hashing.sha256(p.text), status: .done, alignment: .paragraph,
                                                               sentences: [TranslatedSentence(src: p.sentences.map(\.id), ko: ko)], provider: "test", model: nil, promptVersion: "t")
        let result = try TranslatedPDFRenderer.render(document: doc, layout: layout, pdfURL: dir.appendingPathComponent("paper.pdf"), directory: dir)
        XCTAssertEqual(result.overflow, [])
        let pdf = try XCTUnwrap(PDFDocument(url: dir.appendingPathComponent(TranslatedPDFRenderer.pdfFileName)))
        try check(try XCTUnwrap(pdf.page(at: 0)), LayoutRenderIndex.load(from: dir), p.id)
    }

    func testFormulasInATranslatedParagraph() throws {
        let math = ["m1": "W^{R}_{t} \\in \\mathbb{R}^{d}", "m2": "\\nicefrac{1}{2}"]
        try translated("가중치 행렬 ⟦m1⟧의 값은 ⟦m2⟧보다 크다.", math) { page, index, id in
            let drawn = try XCTUnwrap(page.string)
            XCTAssertFalse(drawn.contains("W^(R)"), "set in type, not written out")
            XCTAssertTrue(drawn.contains("nicefrac"), "what KaTeX does not know is written as it is")
            // What is selected in the line, and what a memo is looked up by, is the same text as before.
            let target = try XCTUnwrap(index.targets.first { $0.paragraphID == id }), lines = try XCTUnwrap(target.lines)
            let whole = PaperText.plain("가중치 행렬 ⟦m1⟧의 값은 ⟦m2⟧보다 크다.", inlineMath: math)
            XCTAssertEqual(NotePiece.key(lines.map(\.text).joined()), NotePiece.key(whole))
            for line in lines { XCTAssertEqual(line.x.count, line.text.count + 1); XCTAssertEqual(line.x, line.x.sorted()) }
            // The letters of the matrix stand between the words around them.
            let line = lines[0], w = try XCTUnwrap(line.text.firstIndex(of: "W")), at = line.text.distance(from: line.text.startIndex, to: w)
            let place = CGRect(x: line.x[at], y: target.rects[0].y, width: 9, height: target.rects[0].h)
            XCTAssertTrue(page.selection(for: place)?.string?.contains("W") == true)
        }
    }

    /// "ε-prediction": no line begins with the hyphen, and it is not a letter of the text.
    func testAFormulaKeepsItsHyphen() throws {
        for words in ["가", "가나", "가나다", "가나다라"] {
            let ko = String(repeating: words + " ", count: 12) + String(repeating: "⟦m1⟧-prediction ", count: 9)
            try translated(ko, ["m1": "\\epsilon"]) { _, index, id in
                let lines = try XCTUnwrap(index.targets.first { $0.paragraphID == id }?.lines)
                XCTAssertFalse(lines.contains { $0.text.hasPrefix("-") }, "\(lines.map(\.text))")
                XCTAssertFalse(lines.contains { $0.text.contains(TranslatedPDFRenderer.joiner) })
                for line in lines { XCTAssertEqual(line.x.count, line.text.count + 1) }
            }
        }
    }

    /// A fraction in it makes a paragraph look as if all its lines stood far apart.
    func testTheSpacingOfOtherParagraphs() {
        func block(_ id: Int, size: Double = 10, pitch: Double, lines: Int = 4) -> LayoutBlock {
            let line = LayoutLine(rect: .zero, text: "words", location: 0, length: 5, fontSize: size, bold: false)
            return LayoutBlock(id: "b\(id)", page: 0, rect: .zero, lines: Array(repeating: line, count: lines), role: .body, translate: true, fontSize: size,
                               linePitch: pitch, centered: false, bold: false, text: String(repeating: "words ", count: 10 * lines))
        }
        let blocks = [block(1, pitch: 11), block(2, pitch: 11.2), block(3, pitch: 23), block(4, pitch: 12), block(5, pitch: 11), block(6, size: 8, pitch: 9.6), block(7, size: 8, pitch: 14, lines: 2)]
        let even = TranslatedPDFRenderer.evenlySpaced(LayoutModel(pages: [], blocks: blocks, units: []))
        XCTAssertEqual(even.blocks[2].linePitch, 11.2, accuracy: 0.01)
        XCTAssertEqual(even.blocks[6].linePitch, 9.6, accuracy: 0.01, "small text has its own")
        for i in [0, 1, 3, 4, 5] { XCTAssertEqual(even.blocks[i].linePitch, blocks[i].linePitch) }
    }

    /// The PDF has loose letters where the repaired sentence has its formulas.
    func testSentencesWithFormulasAreFoundInThePDF() throws {
        let pdf = ["Equation (10) reveals that µθ must predict 1 √αt xt− βt √1− ¯ αt ϵ given xt.", "Since xt is available as input to the model, we may choose the parameter-\nization where ϵθ is a function intended to predict ϵ.",
                   "xt−1 ∼pθ(xt−1|xt) is what is sampled."]
        let repaired = ["Equation (10) reveals that ⟦m1⟧ must predict ⟦m2⟧ given ⟦m3⟧.", "Since ⟦m4⟧ is available as input to the model, we may choose the parameterization where ⟦m5⟧ is a function intended to predict ⟦m6⟧.",
                        "⟦m7⟧ is what is sampled."].enumerated().map { Sentence(id: "s\($0.offset)", text: $0.element) }
        let text = pdf.joined(separator: " ")
        let places = try XCTUnwrap(NormalizedText(text).places(of: repaired))
        XCTAssertEqual(places.map { $0.map { (text as NSString).substring(with: $0) } }, pdf)
        XCTAssertNil(NormalizedText(text).places(of: [Sentence(id: "s", text: "No formula in it.")]))
    }

    func testTallFormulasTakeRoom() throws {
        let words = String(repeating: "여러 줄에 걸치는 번역 글이 이어진다. ", count: 3)
        func lines(_ latex: String) throws -> [CGFloat] {
            var gaps: [CGFloat] = []
            try translated(words + "⟦m1⟧ " + words, ["m1": latex]) { _, index, id in
                let rows = try XCTUnwrap(index.targets.first { $0.paragraphID == id }).rects.map(\.rect.midY)
                gaps = zip(rows, rows.dropFirst()).map { $0 - $1 }
            }
            return gaps
        }
        let even = try lines("x_t")
        XCTAssertLessThan(even.max()! - even.min()!, 0.5, "\(even)")
        // It stands in the second line. The two after it keep the distance they have to each other.
        let matrix = try lines("\\begin{bmatrix} a \\\\ b \\\\ c \\end{bmatrix}")
        XCTAssertGreaterThan(matrix[0], 1.6 * matrix[2], "\(matrix)")
        XCTAssertGreaterThan(matrix[1], 1.6 * matrix[2], "\(matrix)")
        XCTAssertLessThan(matrix[2], even[2])
    }
}
