import XCTest
@testable import PaperLensCore

final class PaperFiguresTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("figures"), withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func p(_ id: String, _ text: String) -> Paragraph { Paragraph(id: id, sentences: [Sentence(id: "\(id)-s1", text: text)]) }

    private func document(title: String = "A Title") -> PaperDocument {
        let figures = [
            Figure(id: "f1", images: ["figures/a.png", "figures/gone.png", "figures/b.png"], caption: p("p2", "Two pictures."), label: "Figure 1"),
            Figure(id: "f2", images: ["figures/lost.png"], caption: p("p3", "Not downloaded."), label: "Figure 2"),
            Figure(id: "f3", images: ["figures/drawn.svg"], caption: p("p4", "Drawn in the page."), label: "Figure 3", svg: ["figures/drawn.svg": "<svg/>"]),
        ]
        let paper = Paper(id: "x", source: .arxivHTML, arxivId: nil, title: p("p0", title), authors: [], abstract: p("p1", "Abstract."),
                          sections: [Section(id: "s1", level: 1, blocks: [.paragraph(p("p5", "Text."))] + figures.map(Block.figure))],
                          inlineMath: ["m1": "x"], meta: PaperMeta(extractorVersion: "test"))
        let done = ["p1", "p2", "p3", "p4", "p5"].map {
            TranslatedParagraph(paragraphId: $0, sourceHash: "", status: .done, alignment: .sentence, sentences: [], provider: "test", model: nil, promptVersion: "1")
        }
        return PaperDocument(paper: paper, translation: Translation(paragraphs: Dictionary(uniqueKeysWithValues: done.map { ($0.paragraphId, $0) })))
    }

    func testOnlyFiguresWithPicturesAreShown() throws {
        for name in ["a", "b"] { try Data("x".utf8).write(to: dir.appendingPathComponent("figures/\(name).png")) }
        let out = document().figuresOnly(in: dir)
        XCTAssertEqual(out.paper.figures.map(\.id), ["f1", "f3"])
        XCTAssertEqual(out.paper.figures.first?.images, ["figures/a.png", "figures/b.png"])
        XCTAssertEqual(Set(out.translation.paragraphs.keys), ["p2", "p4"])
        XCTAssertNil(out.paper.abstract)
        XCTAssertEqual(out.paper.inlineMath, ["m1": "x"])
    }

    func testPictureNames() {
        let paper = document(title: "Say What: ⟦m1⟧ and/or Not").paper
        XCTAssertEqual(paper.pictureName(figure: "f1", path: "figures/b.png"), "Say What and or Not - Figure 1-3")
        XCTAssertEqual(paper.pictureName(figure: "f3", path: "figures/drawn.svg"), "Say What and or Not - Figure 3")
        let long = document(title: String(repeating: "word ", count: 40)).paper.pictureName(figure: "f3", path: "figures/drawn.svg")
        XCTAssertLessThanOrEqual(long.count, 60 + " - Figure 3".count)
    }

    // MARK: Pictures of a web page

    func testLabelsOfWebCaptions() {
        XCTAssertEqual(PagePicture.label(of: "Figure 3. Depth"), "Figure 3")
        XCTAssertEqual(PagePicture.label(of: "Fig. 12: Depth"), "Figure 12")
        XCTAssertEqual(PagePicture.label(of: "그림 2. 깊이"), "Figure 2")
        XCTAssertNil(PagePicture.label(of: "Figures like these are common"))
        XCTAssertNil(PagePicture.label(of: "As Figure 3 shows"))
    }

    func testFileNamesOfWebPictures() {
        let files = ["https://a.b/c/one.JPG?w=20", "https://a.b/image", "data:image/svg+xml;base64,AAAA", "data:text/html,x"]
        let picture = PagePicture(shown: "", source: "", math: [:], files: files)
        XCTAssertEqual(files.indices.map { picture.fileName(2, $0) }, ["web2-1.jpg", "web2-2.png", "web2-3.svg", "web2-4.png"])
        XCTAssertEqual(PagePicture(shown: "", source: "", math: [:], files: []).fileName(5, 0), "web5.pdf")
    }

    func testWebPicturesBecomeFigures() {
        let page = [
            PagePicture(shown: "Figure 1. 깊이 ⟦w1⟧ 에서", source: "Figure 1. At depth d", math: ["w1": "d"], files: []),
            PagePicture(shown: "층 ⟦w1⟧", source: "Layer l", math: ["w1": "l"], files: ["https://a.b/x.png", "https://a.b/y.png"]),
            PagePicture(shown: "", source: "", math: [:], files: ["https://a.b/z.gif"]),
        ]
        let out = document().pictures(of: page, translated: true), figures = out.paper.figures
        XCTAssertEqual(figures.map(\.images), [["web1.pdf"], ["web2-1.png", "web2-2.png"], ["web3-1.gif"]])
        XCTAssertEqual(figures.map(\.label), ["Figure 1", nil, nil])
        XCTAssertNil(figures[2].caption)
        // "w1" is another formula in each caption.
        XCTAssertEqual(out.paper.inlineMath, ["caption1-w1": "d", "caption2-w1": "l"])
        XCTAssertEqual(out.translation.paragraphs["caption2"]?.sentences.first?.ko, "층 ⟦caption2-w1⟧")
        XCTAssertEqual(figures[1].caption?.text, "Layer l")
        XCTAssertEqual(out.paper.pictureName(figure: "web2", path: "web2-2.png"), "A Title - Figure 2-2")
        // The page of the original: its caption is the caption.
        let original = document().pictures(of: page, translated: false)
        XCTAssertTrue(original.translation.paragraphs.isEmpty)
        XCTAssertEqual(original.paper.figures[1].caption?.text, "층 ⟦caption2-w1⟧")
    }
}
