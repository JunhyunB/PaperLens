import XCTest
import PDFKit
@testable import PaperLensCore

final class LayoutIndicesTests: XCTestCase {
    private func text(_ parts: [(String, CGFloat)]) -> NSAttributedString {
        parts.reduce(into: NSMutableAttributedString()) { $0.append(NSAttributedString(string: $1.0, attributes: [.font: NSFont(name: "Times New Roman", size: $1.1)!])) }
    }

    func testSmallLettersThatBelongToALetter() {
        for parts in [[("models in which s", 10), ("t ", 7), ("is a matrix", 10)], [("calcium Ca", 10), ("2+", 7), (" ions", 10)], [("trained for 10", 10), ("6", 7), (" steps", 10)],
                      [("the kernel f(x)", 10), ("t ", 7), ("then", 10)], [("the matrix W", 10), ("R", 7), ("t", 7), (" here", 10)]] as [[(String, CGFloat)]] {
            XCTAssertTrue(LayoutIndices.hasIndex(text(parts)), "\(parts)")
        }
    }

    func testSmallLettersThatDoNot() {
        for parts in [[("a useful function", 10), ("1", 7), (" as shown", 10)], [("on the 1", 10), ("st", 7), (" day", 10)], [("D", 10), ("ETECTION", 8), (" of harm", 10)],
                      [("as others did (Smith, 2020)", 10), ("3", 7), (" later", 10)], [("Jane Doe", 10), ("a,b", 7)], [("the end. ", 10), ("2", 7), ("A note", 9)]] as [[(String, CGFloat)]] {
            XCTAssertFalse(LayoutIndices.hasIndex(text(parts)), "\(parts)")
        }
    }

    /// The letters that `\\phi` and `\\epsilon` give in a PDF, and those of fonts for formulas.
    func testGreekOfOtherFonts() {
        XCTAssertTrue(MathRestorer.showsMath("where ϕ is an arbitrary function with a positive co-domain"))
        XCTAssertTrue(MathRestorer.showsMath("Here the sparsity penalty coefficient 𝜆 is set by hand for each run"))
        XCTAssertFalse(MathRestorer.showsMath("where ϕ is a function"), "a few words with a sign among them are a label")
    }

    /// Its text reads like words ("st is a matrix"), so nothing was repaired in such a paragraph.
    func testParagraphsWithAnIndexAreRepaired() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("index-\(UUID().uuidString).pdf"), dir = url.deletingPathExtension()
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: dir) }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try XCTUnwrap(CGDataConsumer(url: url as CFURL).flatMap { CGContext(consumer: $0, mediaBox: &box, nil) })
        ctx.beginPDFPage(nil)
        func draw(_ parts: [(String, CGFloat)], y: CGFloat) {
            ctx.textPosition = CGPoint(x: 108, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(text(parts)), ctx)
        }
        draw([("Models That Keep a State", 16)], y: 700)
        draw([("By recognizing that such a definition can also express models in which s", 10), ("t", 7), (" is a", 10)], y: 640)
        draw([("matrix instead of a vector, we will see a connection to fast weight programmers in later parts.", 10)], y: 628)
        draw([("The second paragraph has a footnote on its last word and no formula in it at all, so that it is", 10)], y: 600)
        draw([("translated as it stands in the paper without any repair", 10), ("1", 7)], y: 588)
        ctx.endPDFPage()
        ctx.closePDF()

        let (doc, _) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        let candidates = MathRestorer.candidates(in: doc)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertTrue(candidates.first?.text.hasPrefix("By recognizing") == true, "\(candidates.map(\.text))")
    }
}
