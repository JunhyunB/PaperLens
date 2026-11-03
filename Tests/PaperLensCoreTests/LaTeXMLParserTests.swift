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
