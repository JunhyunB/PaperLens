import CoreText
import PDFKit
import XCTest
@testable import PaperLensCore

/// Pages in two columns whose lines PDFKit gives in another order (`LayoutExtractor.inReadingOrder`).
final class LayoutOrderTests: XCTestCase {
    private func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat = 10) -> LayoutExtractor.RawLine {
        .init(rect: CGRect(x: x, y: y, width: width, height: 9), text: text, location: -1, length: 0, fontSize: size, bold: false, tabular: false, vertical: false)
    }

    /// Row 1 to 12 of a column.
    private func left(_ row: Int, from x: CGFloat = 55, width: CGFloat = 235) -> LayoutExtractor.RawLine { line("left \(row) of the words that stand here", x: x, y: 600 - 12 * CGFloat(row), width: width) }
    private func right(_ row: Int) -> LayoutExtractor.RawLine { line("right \(row) of the words that stand here", x: 307, y: 600 - 12 * CGFloat(row), width: 235) }

    private func order(_ lines: [LayoutExtractor.RawLine]) -> [String] {
        LayoutExtractor.inReadingOrder(lines, box: CGRect(x: 0, y: 0, width: 612, height: 792)).map { $0.text.replacingOccurrences(of: " of the words that stand here", with: "") }
    }

    private let rows = Array(1...8)
    private var both: [String] { rows.map { "left \($0)" } + rows.map { "right \($0)" } }

    func testColumnsAreReadOneAfterTheOther() {
        XCTAssertEqual(order(rows.map { left($0) } + rows.map(right)), both)
        // The right column before the end of the left one (Gemma Scope, CLIP).
        XCTAssertEqual(order((1...5).map { left($0) } + rows.map(right) + (6...8).map { left($0) }), both)
        // A line from each in turn (JumpReLU).
        XCTAssertEqual(order(rows.flatMap { [right($0), left($0)] }), both)
        // The end of every line later (Gemma).
        let torn = (6...8).map { left($0, width: 130) } + (6...8).map { line("end \($0)", x: 190, y: 600 - 12 * CGFloat($0), width: 100) }
        XCTAssertEqual(order((1...5).map { left($0) } + torn + rows.map(right)), (1...5).map { "left \($0)" } + (6...8).flatMap { ["left \($0)", "end \($0)"] } + rows.map { "right \($0)" })
    }

    /// The short last line of a paragraph, an index and the lines of an equation go where they stand.
    func testWhatIsNoFullLineKeepsItsPlace() {
        let last = line("the end.", x: 55, y: 492, width: 40), index = line("i", x: 120, y: 573, width: 3, size: 7), equation = [line("x =", x: 100, y: 470, width: 20), line("y + z", x: 125, y: 470, width: 30)]
        XCTAssertEqual(order((1...5).map { left($0) } + [index] + rows.map(right) + (6...8).map { left($0) } + [last] + equation),
                       ["left 1", "left 2", "i"] + (3...8).map { "left \($0)" } + ["the end.", "x =", "y + z"] + rows.map { "right \($0)" })
    }

    /// A caption across both columns, in two pieces: what is above it is read before what is below.
    func testLinesAcrossBothColumns() {
        let caption = [line("Figure 2: The words of a wide caption", x: 55, y: 540, width: 236), line("go on over here", x: 293, y: 540, width: 249)]
        let above = [1, 2, 3, 4], below = [6, 7, 8, 9]
        let page = above.map { left($0) } + above.map(right) + caption + below.map { left($0) } + below.map(right)
        XCTAssertEqual(order(page), page.map { $0.text.replacingOccurrences(of: " of the words that stand here", with: "") })
        XCTAssertEqual(order(above.map(right) + below.map { left($0) } + above.map { left($0) } + caption + below.map(right)), order(page))
    }

    /// These are in order already, or have no two columns.
    func testOtherPagesStayAsTheyAre() {
        // A table at the top of the right column that comes first, cell after cell.
        let cells = (0..<4).flatMap { c in (0..<3).map { r in line("4 days on CPU \(c)\(r)", x: 310 + 60 * CGFloat(c), y: 640 - 12 * CGFloat(r), width: 35) } }
        let table = cells + rows.map { left($0) } + rows.map(right)
        XCTAssertEqual(order(table), cells.map(\.text) + both)
        // One column, with two boxes beside each other.
        let text = (1...9).map { line("a line of the only column \($0)", x: 55, y: 400 - 12 * CGFloat($0), width: 487) }
        let boxes = text + rows.flatMap { [right($0), left($0)] }
        XCTAssertEqual(order(boxes).first, text[0].text)
        XCTAssertEqual(order(boxes).suffix(2), ["right 8", "left 8"])
    }

    /// A click on a sentence marks its own lines, also when the lines of another column stand between them in the text of the page.
    func testSentencesAreFoundInLinesThatWereMoved() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("layout-order-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try XCTUnwrap(CGDataConsumer(url: url as CFURL).flatMap { CGContext(consumer: $0, mediaBox: &box, nil) })
        let texts = ["The left column has a sentence that", "On the right another one begins and", "goes on in the line below it.", "ends in its second line as well."]
        ctx.beginPDFPage(nil)
        for (i, text) in texts.enumerated() {
            ctx.textPosition = CGPoint(x: 72, y: 700 - 20 * CGFloat(i))
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName("Times-Roman" as CFString, 10, nil)])), ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        let pdf = try XCTUnwrap(PDFDocument(url: url)), string = try XCTUnwrap(pdf.page(at: 0)?.string) as NSString
        func block(_ id: String, _ rows: [Int]) -> LayoutBlock {
            let lines = rows.map { i in LayoutLine(rect: CGRect(x: 72, y: 698 - 20 * CGFloat(i), width: 200, height: 10), text: texts[i], location: string.range(of: texts[i]).location, length: (texts[i] as NSString).length, fontSize: 10, bold: false) }
            return LayoutBlock(id: id, page: 0, rect: lines[0].rect.union(lines[1].rect), lines: lines, role: .body, translate: true, fontSize: 10, linePitch: 12, centered: false, bold: false, text: rows.map { texts[$0] }.joined(separator: " "))
        }
        let left = block("b1", [0, 2]), right = block("b2", [1, 3]), starts = [0: (left.lines + right.lines).map(\.location)]
        XCTAssertFalse(starts[0]!.contains(NSNotFound))
        for (block, rows) in [(left, [0, 2]), (right, [1, 3])] {
            let paragraph = Paragraph(id: block.id, sentences: [Sentence(id: block.id + "-s1", text: block.text)])
            let found = TranslatedPDFRenderer.sourceRects(paragraph: paragraph, blocks: [block], pdf: pdf, pageStrings: [string], starts: starts)
            XCTAssertEqual(found.map(\.approximate), [false])
            XCTAssertEqual(found[0].rects.map { Int(((700 - $0.rect.midY) / 20).rounded()) }, rows)
        }
    }
}
