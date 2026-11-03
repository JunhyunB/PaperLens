import XCTest
@testable import PaperLensCore

final class MathRestorerTests: XCTestCase {
    func testLooksMathy() {
        XCTAssertTrue(MathRestorer.looksMathy("Given an input sequence X= {x1,...,xM }, let h(l−1) denote the hidden state."))
        XCTAssertTrue(MathRestorer.looksMathy("where γ(·) denotes layer normalization"))
        XCTAssertFalse(MathRestorer.looksMathy("We thank the reviewers for their helpful comments on this work."))
    }

    func testApplyConvertsLatexToPlaceholders() {
        let original = Paragraph(id: "p5", sentences: [
            Sentence(id: "p5-s1", text: "Given an input sequence X= {x1,...,xM }, let h(l−1) denote the hidden state at position m entering layer l."),
            Sentence(id: "p5-s2", text: "It is initialized as h(0) m = emb(xm) + pos(m). (1)"),
        ])
        var paper = Paper(id: "t", source: .pdf, arxivId: nil, title: Paragraph(id: "p1", sentences: [Sentence(id: "p1-s1", text: "T")]),
                          authors: [], abstract: nil,
                          sections: [Section(id: "sec1", level: 1, heading: nil, blocks: [.paragraph(original)])],
                          inlineMath: ["m3": "\\alpha"], meta: PaperMeta(extractorVersion: "pdfkit-1"))
        let restored = "Given an input sequence $X=\\{x_1,\\ldots,x_M\\}$, let $h_m^{(l-1)}$ denote the hidden state at position $m$ entering layer $l$. It is initialized as $$h_m^{(0)} = \\operatorname{emb}(x_m) + \\operatorname{pos}(m). \\tag{1}$$"
        let result = MathRestorer.apply(restoredText: restored, to: original, in: &paper)
        guard case .applied(let count) = result else { return XCTFail("rejected: \(result)") }
        XCTAssertEqual(count, 5)
        let updated = paper.paragraph(id: "p5")!
        XCTAssertEqual(updated.sentences.count, 2)
        XCTAssertTrue(updated.sentences[0].text.contains("⟦m4⟧"))          // numbering continues after m3
        XCTAssertTrue(updated.sentences[1].text.hasSuffix("(1)"))           // \tag stripped, number kept
        XCTAssertFalse(paper.inlineMath.values.contains { $0.contains("\\tag") })
        XCTAssertEqual(paper.meta.restoredMath, ["p5"])
        for id in MathPlaceholder.ids(in: updated.text) { XCTAssertNotNil(paper.inlineMath[id]) }
    }

    func testApplyRejectsOutputWithoutMath() {
        let original = Paragraph(id: "p7", sentences: [Sentence(id: "p7-s1", text: "Some text with x = y here.")])
        var paper = Paper(id: "t", source: .pdf, arxivId: nil, title: Paragraph(id: "p1", sentences: [Sentence(id: "p1-s1", text: "T")]),
                          authors: [], abstract: nil, sections: [Section(id: "sec1", level: 1, blocks: [.paragraph(original)])],
                          inlineMath: [:], meta: PaperMeta(extractorVersion: "pdfkit-1"))
        XCTAssertEqual(MathRestorer.apply(restoredText: "Some text with x = y here.", to: original, in: &paper), .rejected("no math markers"))
    }
}
