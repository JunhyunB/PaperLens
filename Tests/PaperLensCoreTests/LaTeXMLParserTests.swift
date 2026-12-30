import XCTest
@testable import PaperLensCore

final class LaTeXMLParserTests: XCTestCase {
    func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "html", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testAttentionAr5iv() throws {
        let html = try fixture("ar5iv-1706.03762")
        let result = try LaTeXMLParser().parse(html: html, baseURL: URL(string: "https://ar5iv.labs.arxiv.org/html/1706.03762")!,
                                               source: .ar5iv, arxivId: ArxivID(parsing: "1706.03762"))
        let paper = result.paper
        XCTAssertEqual(paper.title.text, "Attention Is All You Need")
        XCTAssertEqual(paper.authors.count, 8)
        XCTAssertTrue(paper.authors.contains("Ashish Vaswani"))
        XCTAssertNotNil(paper.abstract)
        XCTAssertTrue(paper.abstract!.sentences.count >= 5)

        let stats = paper.stats
        XCTAssertGreaterThanOrEqual(stats.sections, 10)
        XCTAssertGreaterThanOrEqual(stats.equations, 5)
        XCTAssertGreaterThanOrEqual(stats.figures, 1)
        XCTAssertGreaterThanOrEqual(stats.tables, 3)
        XCTAssertGreaterThan(stats.inlineMath, 50)

        // Attention equation is a display equation with a number.
        let eqs = paper.sections.flatMap(\.blocks).compactMap { if case .equation(let e) = $0 { return e } else { return nil } }
        XCTAssertTrue(eqs.contains { $0.latex.contains("softmax") && $0.number == "(1)" })

        // Images resolve to absolute ar5iv URLs.
        XCTAssertTrue(result.downloads.allSatisfy { $0.remoteURL.host == "ar5iv.labs.arxiv.org" })
        XCTAssertTrue(result.downloads.contains { $0.remoteURL.path.hasSuffix("ModalNet-21.png") })

        assertInvariants(paper)
    }

    /// A tcolorbox is an SVG with HTML inside. Outside a figure it was left out with all its text (up to 0.0.7).
    func testBoxesAndPicturesInTheText() throws {
        func fo(_ inside: String) -> String { "<foreignObject><span class=\"ltx_foreignobject_container\"><span class=\"ltx_inline-block ltx_minipage\">\(inside)</span></span></foreignObject>" }
        let html = """
        <html><body><article class="ltx_document"><h1 class="ltx_title ltx_title_document">T</h1><section class="ltx_section" id="S1"><h2 class="ltx_title">Intro</h2>
        <div class="ltx_para"><p class="ltx_p">Text before <img class="ltx_graphics" src="x/icon.png" width="13" height="13"> the box.</p></div>
        <div class="ltx_para"><span class="ltx_inline-block"><svg class="ltx_picture" width="477.38" height="111.81"><g><path d="M 0 0"/></g>
        \(fo("<span class='ltx_p'><span class='ltx_text'>Main Results</span></span>"))
        \(fo("<span class='ltx_p'>Alignment of <math alttext='x'></math> arises in two cases.</span><span class='ltx_itemize'><span class='ltx_item'><span class='ltx_tag ltx_tag_item'>•</span><span class='ltx_para'><span class='ltx_p'>The first case.</span></span></span></span><span class='ltx_listing'><span class='ltx_listingline'>a = 1</span><span class='ltx_listingline'>b = 2</span></span>"))
        </svg></span></div>
        <div class="ltx_para"><p class="ltx_p"><img class="ltx_graphics" src="x/wide.png" width="400" height="200"></p></div>
        <div class="ltx_para"><svg class="ltx_picture" width="200" height="100"><path d="M 1 1"/></svg></div>
        <figure class="ltx_figure"><img class="ltx_graphics" src="x/one.png"><figcaption class="ltx_caption">Figure 1: One.</figcaption></figure>
        </section></article></body></html>
        """
        let result = try LaTeXMLParser().parse(html: html, baseURL: URL(string: "https://arxiv.org/html/2601.00001")!, source: .arxivHTML, arxivId: ArxivID(parsing: "2601.00001"))
        let blocks = result.paper.sections.flatMap(\.blocks)
        let kinds = blocks.map { b -> String in
            switch b {
            case .paragraph(let p): return p.text
            case .list(let l): return "list: " + l.items.map(\.text).joined(separator: "|")
            case .code(let c): return "code: " + c.text
            case .figure(let f): return "figure: " + f.images.joined(separator: "|")
            default: return "other"
            }
        }
        XCTAssertEqual(kinds, ["Text before the box.", "Main Results", "Alignment of ⟦m1⟧ arises in two cases.", "list: The first case.", "code: a = 1\nb = 2",
                               "figure: figures/pic1-1.png", "figure: figures/pic2-1.svg", "figure: figures/fig1-1.png"])
        XCTAssertEqual(result.downloads.map(\.remoteURL.lastPathComponent), ["wide.png", "one.png"])
    }

    func testGraphRAGArxiv() throws {
        let html = try fixture("arxiv-2404.16130")
        let result = try LaTeXMLParser().parse(html: html, baseURL: URL(string: "https://arxiv.org/html/2404.16130v1")!,
                                               source: .arxivHTML, arxivId: ArxivID(parsing: "2404.16130v1"))
        let paper = result.paper
        XCTAssertTrue(paper.title.text.hasPrefix("From Local to Global"))
        XCTAssertGreaterThanOrEqual(paper.stats.sections, 15)
        XCTAssertGreaterThanOrEqual(paper.stats.lists, 3)
        XCTAssertGreaterThanOrEqual(paper.stats.figures, 2)
        XCTAssertTrue(result.downloads.contains { $0.remoteURL.absoluteString == "https://arxiv.org/html/2404.16130v1/Level0Multihop.jpg" })
        // TikZ pictures become inline SVG files.
        XCTAssertFalse(result.inlineFiles.isEmpty)
        assertInvariants(paper)
    }

    func assertInvariants(_ paper: Paper, file: StaticString = #filePath, line: UInt = #line) {
        let paragraphs = paper.translatableParagraphs()
        var seen = Set<String>()
        for p in paragraphs {
            XCTAssertFalse(p.sentences.isEmpty, "empty paragraph \(p.id)", file: file, line: line)
            XCTAssertTrue(seen.insert(p.id).inserted, "duplicate paragraph id \(p.id)", file: file, line: line)
            for s in p.sentences {
                XCTAssertTrue(seen.insert(s.id).inserted, "duplicate sentence id \(s.id)", file: file, line: line)
                XCTAssertFalse(s.text.isEmpty, file: file, line: line)
                for m in MathPlaceholder.ids(in: s.text) {
                    XCTAssertNotNil(paper.inlineMath[m], "unresolved placeholder \(m)", file: file, line: line)
                }
            }
        }
        // No footnote junk or raw MathML leaked into text.
        for p in paragraphs {
            XCTAssertFalse(p.text.contains("footnotemark"), p.id, file: file, line: line)
            XCTAssertFalse(p.text.contains("<math"), p.id, file: file, line: line)
        }
        // Round trip through JSON (whole-second date so ISO8601 compares equal).
        var rounded = paper
        rounded.meta.fetchedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let doc = PaperDocument(paper: rounded)
        let data = try! JSONCoding.encoder.encode(doc)
        let back = try! JSONCoding.decoder.decode(PaperDocument.self, from: data)
        XCTAssertTrue(back.paper == rounded, "JSON round trip changed the paper", file: file, line: line)
    }
}
