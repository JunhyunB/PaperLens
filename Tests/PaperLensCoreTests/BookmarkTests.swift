import XCTest
@testable import PaperLensCore

final class BookmarkTests: XCTestCase {
    private func p(_ id: String, _ text: String) -> Paragraph { Paragraph(id: id, sentences: [Sentence(id: "\(id)-s1", text: text)]) }

    private func document(_ sections: [Section], title: String = "T", done: [String: String] = [:]) -> PaperDocument {
        let paper = Paper(id: "t", source: .arxivHTML, arxivId: nil, title: p("p0", title), authors: [], abstract: nil, sections: sections,
                          inlineMath: ["m1": "\\Sigma"], meta: PaperMeta(extractorVersion: "t"))
        var translation = Translation()
        for (id, ko) in done {
            translation.paragraphs[id] = TranslatedParagraph(paragraphId: id, sourceHash: "h", status: .done, alignment: .sentence,
                                                                 sentences: [TranslatedSentence(src: ["\(id)-s1"], ko: ko)], provider: "t", model: nil, promptVersion: "t")
        }
        return PaperDocument(paper: paper, translation: translation)
    }

    private let ten = "aaaaaaaaaa"

    func testPercentAndSectionOfAPaper() throws {
        let doc = document([
            Section(id: "s1", level: 1, number: "1", heading: p("p1", ten), blocks: [.paragraph(p("p2", ten)), .paragraph(p("p3", ten))]),
            Section(id: "s2", level: 2, number: "1.1", heading: p("p4", ten), blocks: [.list(ListBlock(id: "l", ordered: false, items: [p("p5", ten), p("p6", ten)]))]),
        ], title: ten, done: ["p4": "행렬 ⟦m1⟧의 분해"])
        let order = ReadingOrder(paper: doc.paper)
        let a = try XCTUnwrap(Bookmark(doc, order: order, paragraphID: "p2"))
        XCTAssertEqual(a.percent, 43)   // 3 of 7
        XCTAssertEqual(a.section, "1 " + ten, "not translated yet: the original")
        let b = try XCTUnwrap(Bookmark(doc, order: order, paragraphID: "p5"))
        XCTAssertEqual(b.percent, 86)
        XCTAssertEqual(b.section, "1.1 행렬 Σ의 분해")
        XCTAssertEqual(Bookmark(doc, order: order, paragraphID: "p6")?.percent, 100)
        XCTAssertNil(Bookmark(doc, order: order, paragraphID: "p0")?.section)
        XCTAssertNil(Bookmark(doc, order: order, paragraphID: "p99"))
    }

    func testHeadingsOfPagesAndPDFs() throws {
        let doc = document([Section(id: "s", level: 1, blocks: (1...5).map { .paragraph(p("p\($0)", "text \($0)")) })])
        func unit(_ n: Int, _ tag: String, hidden: Bool? = nil) -> WebPageIndex.Unit { .init(id: "p\(n)", key: "text \(n)", tag: tag, hidden: hidden) }
        let web = WebPageIndex(url: "https://x", title: "T", units: [unit(1, "H1"), unit(2, "P"), unit(3, "H2"), unit(4, "P"), unit(5, "P", hidden: true)])
        let order = ReadingOrder(paper: doc.paper, web: web)
        XCTAssertNil(order.heading(of: "p2"), "the only h1 is the title of the page")
        XCTAssertEqual(order.heading(of: "p4"), "p3")
        XCTAssertEqual(order.percent(through: "p4"), 100, "folded text does not count")
        XCTAssertEqual(Bookmark(doc, order: order, paragraphID: "p4", heading: "p1")?.section, "text 1", "what the page says comes first")
        XCTAssertNil(Bookmark(doc, order: order, paragraphID: "p4", heading: "")?.section)
        XCTAssertEqual(Bookmark(doc, order: order, paragraphID: "p4", heading: "", words: "2 New heading")?.section, "2 New heading")

        func block(_ n: Int, _ role: LayoutBlock.Role) -> LayoutBlock {
            LayoutBlock(id: "b\(n)", page: 0, rect: .zero, lines: [], role: role, translate: true, fontSize: 10, linePitch: 12, centered: false, bold: false, text: "text \(n)")
        }
        let layout = LayoutModel(pages: [], blocks: [block(1, .heading), block(2, .body), block(3, .body)],
                                 units: [.init(paragraphID: "p1", blockIDs: ["b1"]), .init(paragraphID: "p2", blockIDs: ["b2", "b3"])])
        XCTAssertEqual(ReadingOrder(paper: doc.paper, layout: layout).heading(of: "p2"), "p1")
    }

    func testStaysWithItsTextWhenThePageChanges() throws {
        func page(_ texts: [String]) -> PaperDocument {
            document([Section(id: "s", level: 1, blocks: texts.enumerated().map { .paragraph(p("p\($0.offset + 1)", $0.element)) })])
        }
        let before = page(["one", "two", "three", "four"])
        var notes = PaperNotes()
        XCTAssertTrue(notes.isEmpty)
        notes.bookmark = Bookmark(before, order: ReadingOrder(paper: before.paper), paragraphID: "p2", date: Date(timeIntervalSince1970: 5))
        XCTAssertFalse(notes.isEmpty, "a bookmark alone is worth a file")
        let after = page(["new", "one", "two", "three", "four"])
        notes.reanchorBookmark(in: after, order: ReadingOrder(paper: after.paper))
        XCTAssertEqual(notes.bookmark?.anchor.paragraphID, "p3")
        XCTAssertEqual(notes.bookmark?.date, Date(timeIntervalSince1970: 5))
        // Its paragraph was rewritten: as far down as before.
        let rewritten = page(["new", "one", "zwei", "three", "four"])
        notes.reanchorBookmark(in: rewritten, order: ReadingOrder(paper: rewritten.paper))
        XCTAssertEqual(notes.bookmark?.anchor.paragraphID, "p3")
        XCTAssertEqual(notes.bookmark?.anchor.source, "zwei")
    }

    func testFileOfAnOlderVersionStillOpens() throws {
        let old = #"{"version": 1, "memos": [], "conversations": []}"#
        XCTAssertNil(try JSONCoding.decoder.decode(PaperNotes.self, from: Data(old.utf8)).bookmark)
        let doc = document([Section(id: "s", level: 1, blocks: [.paragraph(p("p1", "one"))])])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("paperlens-bookmark-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var notes = PaperNotes()
        notes.bookmark = Bookmark(doc, order: ReadingOrder(paper: doc.paper), paragraphID: "p1", date: Date(timeIntervalSince1970: 1000))
        try notes.save(to: dir)
        XCTAssertEqual(PaperNotes.load(from: dir), notes)
    }

    func testWhen() throws {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Seoul"))
        func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date { c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))! }
        let doc = document([Section(id: "s", level: 1, blocks: [.paragraph(p("p1", "one"))])])
        func when(_ date: Date) -> String? {
            Bookmark(doc, order: ReadingOrder(paper: doc.paper), paragraphID: "p1", date: date)?.when(now: at(2026, 12, 26, 0, 30), calendar: c)
        }
        XCTAssertEqual(when(at(2026, 12, 26, 0, 5)), "today 0:05")
        XCTAssertEqual(when(at(2026, 12, 25, 23, 10)), "yesterday 23:10")
        XCTAssertEqual(when(at(2026, 12, 3, 9, 0)), "Dec 3 9:00")
        XCTAssertEqual(when(at(2025, 12, 31, 9, 0)), "Dec 31, 2025")
    }

    /// Two columns on a page 600 wide: b1 to b3 at the left, b4 at the right. p2 goes on from b3 to b4.
    func testEndsOfPDFParagraphs() throws {
        func block(_ n: Int, _ rect: CGRect, page: Int = 0) -> LayoutBlock {
            LayoutBlock(id: "b\(n)", page: page, rect: rect, lines: [], role: .body, translate: true, fontSize: 10, linePitch: 12, centered: false, bold: false, text: "text \(n)")
        }
        let layout = LayoutModel(pages: [.init(index: 0, width: 600, height: 800)], blocks: [
            block(0, CGRect(x: 100, y: 760, width: 400, height: 20)),
            block(1, CGRect(x: 60, y: 600, width: 230, height: 100)),
            block(2, CGRect(x: 60, y: 540, width: 90, height: 12)),    // 48 free above it
            block(3, CGRect(x: 60, y: 400, width: 230, height: 139)),  // touches the one above
            block(4, CGRect(x: 310, y: 600, width: 230, height: 100)),
        ], units: [.init(paragraphID: "p0", blockIDs: ["b0"]), .init(paragraphID: "p1", blockIDs: ["b1"]),
                   .init(paragraphID: "p2", blockIDs: ["b2"]), .init(paragraphID: "p3", blockIDs: ["b3", "b4"])])
        let ends = LayoutEnds(layout, title: "p0")
        XCTAssertNil(ends.end(of: "p0"), "no line under the title")

        let first = try XCTUnwrap(ends.end(of: "p1"))
        XCTAssertEqual(first.room, 48)
        XCTAssertEqual(first.y, 592)
        XCTAssertTrue(first.wordsAtLeft)
        XCTAssertEqual(first.margin, 60)
        let short = try XCTUnwrap(ends.end(of: "p2"))
        XCTAssertEqual(short.right, 290, "as wide as the column, not as the short line")
        XCTAssertEqual(short.room, 1)
        let last = try XCTUnwrap(ends.end(of: "p3"))
        XCTAssertEqual(last.left, 310, "where the paragraph ends")
        XCTAssertFalse(last.wordsAtLeft)
        XCTAssertEqual(last.margin, 60)

        XCTAssertEqual(ends.readBlocks(of: "p2").count, 3)
        XCTAssertFalse(ends.readBlocks(of: "p2").contains { $0.minX == 310 }, "the right column is still to be read")

        XCTAssertEqual(ends.end(at: CGPoint(x: 200, y: 590), page: 0)?.paragraphID, "p1")
        XCTAssertNil(ends.end(at: CGPoint(x: 200, y: 650), page: 0), "in the text")
        XCTAssertEqual(ends.end(at: CGPoint(x: 30, y: 530), page: 0)?.paragraphID, "p2", "beside the column")
        XCTAssertNil(ends.end(at: CGPoint(x: 200, y: 590), page: 1))
        XCTAssertEqual(ends.nearest(to: CGPoint(x: 400, y: 100), page: 0)?.paragraphID, "p3")
    }
}
