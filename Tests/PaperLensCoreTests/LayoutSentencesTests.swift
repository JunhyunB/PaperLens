import CoreText
import XCTest
@testable import PaperLensCore

/// Sentences that a page cuts in two (`LayoutSentences`).
final class LayoutSentencesTests: XCTestCase {
    private typealias Line = (page: Int, text: String, x: CGFloat, y: CGFloat, width: CGFloat?, size: CGFloat, bold: Bool)

    private func line(_ page: Int, _ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat? = nil, size: CGFloat = 10, bold: Bool = false) -> Line { (page, text, x, y, width, size, bold) }

    /// Imports a PDF of these lines. Those with a width are stretched to it, as in a justified paragraph.
    private func imported(_ lines: [Line]) throws -> (texts: [String], layout: LayoutModel) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("layout-sentences-\(UUID().uuidString).pdf"), dir = url.deletingPathExtension()
        defer { [url, dir].forEach { try? FileManager.default.removeItem(at: $0) } }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try XCTUnwrap(CGDataConsumer(url: url as CFURL).flatMap { CGContext(consumer: $0, mediaBox: &box, nil) })
        for page in 0...(lines.map(\.page).max() ?? 0) {
            ctx.beginPDFPage(nil)
            for l in lines where l.page == page {
                let font = CTFontCreateWithName((l.bold ? "Times-Bold" : "Times-Roman") as CFString, l.size, nil)
                let text = CTLineCreateWithAttributedString(NSAttributedString(string: l.text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
                ctx.textPosition = CGPoint(x: l.x, y: l.y)
                CTLineDraw(l.width.flatMap { CTLineCreateJustifiedLine(text, 1, Double($0)) } ?? text, ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let (doc, layout) = try LayoutExtractor.importPaper(pdfURL: url, into: dir)
        return (doc.paper.translatableParagraphs().map(\.text), layout)
    }

    /// The end of the page is also the end of the column, and a footnote and a caption stand before the rest.
    func testSentencesGoOnAfterAFootnoteAndACaption() throws {
        let texts = try imported([
            line(0, "The model keeps what it has read so far in a memory and looks up the rows that are close to the next one. How", 72, 144, 468),
            line(0, "many of them it needs is not known before the text begins, so we let the model itself choose the number and it", 72, 132, 468),
            line(0, "1The rows are those of the second table, which we print at the end of the text for everyone who wants to check.", 72, 96, size: 8),
            line(0, "Published as a paper of the Conference", 72, 750), line(1, "Published as a paper of the Conference", 72, 750), line(2, "Published as a paper of the Conference", 72, 750),
            line(1, "Figure 1: How many rows the model reads for a text of this length.", 72, 700, size: 9),
            line(1, "takes about ten of them for every page. The same holds for a model that is twice as large, although it could keep", 72, 660, 468),
            line(1, "more of them than the small one.", 72, 648),
            line(1, "The next paragraph is another one.", 72, 624),
        ]).texts
        XCTAssertTrue(texts.contains { $0.contains("choose the number and it takes about ten of them") && $0.hasSuffix("than the small one.") }, "\(texts)")
        for alone in ["1The rows", "Figure 1:", "The next paragraph"] { XCTAssertTrue(texts.contains { $0.hasPrefix(alone) }, "\(alone): \(texts)") }
    }

    /// The second line of an item begins further to the right, so it is a block of its own, and with a capital it looks like the next paragraph.
    func testItemsOfAListStayWholeAndApart() throws {
        let (texts, layout) = try imported([
            line(0, "We compare three models that differ in the size of their memory and in nothing else, and all of them read the same", 72, 700, 468),
            line(0, "text one time:", 72, 688),
            line(0, "• the first one is the model that we have trained for the table above, and it reads all of the pictures from", 90, 664, 450),
            line(0, "ImageNet that have a name", 100, 652),
            line(0, "• the second model has half of the memory", 90, 634),
            line(0, "• the third one has none", 90, 616),
        ])
        XCTAssertEqual(texts.suffix(3), ["• the first one is the model that we have trained for the table above, and it reads all of the pictures from ImageNet that have a name",
                                         "• the second model has half of the memory", "• the third one has none"])
        XCTAssertFalse(layout.blocks.contains(where: \.centered))
    }

    func testHeadingsOfTwoLines() throws {
        let texts = try imported([
            line(0, "The Title of the Paper", 200, 740, size: 18),
            line(0, "4.1 What a model of this size can keep in the memory that it has, and why the size of", 72, 700, 468, size: 12, bold: true),
            line(0, "Memory Matters", 96, 686, size: 12, bold: true),
            line(0, "The text below the heading is a paragraph of its own, and it is long enough to be one of them when the page is", 72, 660, 468),
            line(0, "read by the program.", 72, 648),
        ]).texts
        XCTAssertTrue(texts.contains { $0.hasPrefix("4.1 What a model") && $0.hasSuffix("the size of Memory Matters") }, "\(texts)")
        XCTAssertTrue(texts.contains { $0.hasPrefix("The text below") }, "\(texts)")
    }

    /// Two blocks at the end and at the beginning of a page.
    private func isJoined(_ end: String, _ beginning: String, width: CGFloat = 468, between: LayoutBlock.Role? = nil) -> Bool {
        func block(_ id: String, _ page: Int, _ y: CGFloat, _ text: String, width: CGFloat = 468, role: LayoutBlock.Role = .body) -> LayoutBlock {
            let rect = CGRect(x: 72, y: y, width: width, height: 10)
            return LayoutBlock(id: id, page: page, rect: rect, lines: [LayoutLine(rect: rect, text: text, location: -1, length: 0, fontSize: 10, bold: false)], role: role, translate: role != .math,
                               fontSize: 10, linePitch: 12, centered: false, bold: false, text: text)
        }
        var blocks = [block("a", 0, 300, "The other lines of this page tell how wide the text of the paper is, and it is read in small letters everywhere."), block("b", 0, 100, end, width: width)]
        if let between { blocks.append(block("c", 0, 80, "x = y", role: between)) }
        blocks.append(block("d", 1, 700, beginning))
        let area = [CGRect(x: 72, y: 72, width: 468, height: 648)]
        let units = blocks.filter(\.translate).map { LayoutUnit(paragraphID: $0.id, blockIDs: [$0.id]) }
        return LayoutSentences.joined(units, blocks: &blocks, columns: [0: area, 1: area]).contains { $0.blockIDs == ["b", "d"] }
    }

    func testWhatCannotGoOnStaysApart() {
        let cut = "We compare it with the best of the models that were trained on the pictures of the"
        XCTAssertTrue(isJoined(cut, "ImageNet collection, and it is better."))
        XCTAssertFalse(isJoined(cut, "The next paragraph."), "\"the\" is a word of the paper: it begins a sentence here")
        XCTAssertFalse(isJoined(cut, "ImageNet collection, and it is better.", between: .math), "the equation is what comes next")
        XCTAssertFalse(isJoined(cut, "Figure 3 | ImageNet and the models that were trained on it."), "a caption")
        XCTAssertFalse(isJoined(cut, "ImageNet Top-1 ImageNet Top-5 CIFAR-10"), "labels")
        XCTAssertFalse(isJoined("We compare it with the best of all the models that were trained on many pictures.4", "ImageNet has more of them."), "a footnote stands behind the full stop")
        XCTAssertFalse(isJoined("We compare it with the best of the models that we know, and they are", "• the first one"))
        XCTAssertFalse(isJoined("Top Bottom Left Right Front Back North South East West", "of the page"), "labels")
        XCTAssertFalse(isJoined("The last line of a paragraph that lost its full stop somewhere", "of the page", width: 250), "there was room for the next word")
        XCTAssertTrue(LayoutSentences.beginsItem("3We have more of them.", after: "") && LayoutSentences.beginsItem("(ii) the other", after: "one,") && LayoutSentences.beginsItem("A.2 Results", after: ""))
        XCTAssertFalse(["7B models", "[33] and others", "3.5 billion words", "– which is more"].contains { LayoutSentences.beginsItem($0, after: "") })
        XCTAssertFalse(LayoutSentences.beginsItem("3. The rest of it", after: "as shown in Figure"))
    }
}
