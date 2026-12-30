import XCTest
@testable import PaperLensCore

/// Copies of papers in an ordinary folder that follows the sidebar.
final class PlainFolderTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var source: URL { base.appendingPathComponent("library/x") }
    private var plain: PlainFolder { PlainFolder(root: base.appendingPathComponent("Documents/PaperLens")) }

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("paperlens-plain-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: source.appendingPathComponent("figures"), withIntermediateDirectories: true)
        try Data("pdf".utf8).write(to: source.appendingPathComponent("paper.pdf"))
        try Data("png".utf8).write(to: source.appendingPathComponent("figures/f 1.png"))
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    private func document(_ id: String = "2401.00001", title: String = "Attention: All You Need?") -> PaperDocument {
        func p(_ id: String, _ text: String) -> Paragraph { Paragraph(id: id, sentences: [Sentence(id: id + "-s1", text: text)]) }
        var meta = PaperMeta(extractorVersion: "t")
        meta.pdfPath = "paper.pdf"
        var doc = PaperDocument(paper: Paper(id: id, source: .arxivHTML, arxivId: id, title: p("t", title), authors: ["A. Author"], abstract: p("a", "An abstract."),
                                             sections: [Section(id: "S1", level: 1, heading: p("h", "Intro"), blocks: [.paragraph(p("p1", "With ⟦m1⟧ math.")),
                                                 .figure(Figure(id: "f1", images: ["figures/f 1.png"], caption: p("c", "A caption."), label: "Figure 1"))])],
                                             inlineMath: ["m1": "x^2"], meta: meta))
        doc.translation = Translation(targetLanguage: "ja")
        for q in doc.paper.translatableParagraphs() {
            doc.translation.paragraphs[q.id] = TranslatedParagraph(paragraphId: q.id, sourceHash: Hashing.sha256(q.text), status: .done, alignment: .sentence,
                                                                   sentences: q.sentences.map { TranslatedSentence(src: [$0.id], ko: "訳 " + $0.text) }, provider: "t", model: nil, promptVersion: "t")
        }
        return doc
    }

    private func exists(_ path: String) -> Bool { fm.fileExists(atPath: plain.root.appendingPathComponent(path).path) }

    func testFilesOfAPaper() throws {
        let path = try plain.save(document(), from: source, folder: "Read/Later", last: nil)
        XCTAssertEqual(path, "Read-Later/Attention - All You Need")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: plain.root.appendingPathComponent(path).path).sorted(), ["Translation.md", "figures", "paper.pdf"])
        let text = try String(contentsOf: plain.root.appendingPathComponent(path + "/Translation.md"), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# 訳 Attention: All You Need?\n"), text)
        XCTAssertTrue(text.contains("## Abstract"))
        XCTAssertTrue(text.contains("訳 With $x^2$ math."))
        XCTAssertTrue(text.contains("![Figure 1](figures/f%201.png)"), text)
        XCTAssertTrue(text.contains("<https://arxiv.org/abs/2401.00001>"))
        for vault in ["[[", "제목", "초록", "번역", "---"] { XCTAssertFalse(text.contains(vault), vault) }
    }

    /// A title the translation left in English is written once.
    func testTitleOnce() throws {
        var doc = document()
        XCTAssertTrue(MarkdownRenderer.renderPlain(document: doc).contains("\n*Attention: All You Need?*\n"))
        doc.translation.paragraphs["t"]?.sentences = [TranslatedSentence(src: ["t-s1"], ko: "Attention: All You Need?")]
        XCTAssertFalse(MarkdownRenderer.renderPlain(document: doc).contains("*Attention"))
    }

    func testSavedAgainInTheSamePlace() throws {
        let path = try plain.save(document(), from: source, folder: nil, last: nil)
        XCTAssertEqual(try plain.save(document(), from: source, folder: nil, last: path), path)
        // Deleted in the app and added again: the app does not remember, the folder does.
        XCTAssertEqual(try plain.save(document(), from: source, folder: nil, last: nil), path)
        // Another paper with the same title.
        XCTAssertEqual(try plain.save(document("2401.00002"), from: source, folder: nil, last: nil), path + " (2)")
        // Moved away or deleted by hand: made again.
        try fm.removeItem(at: plain.root.appendingPathComponent(path))
        XCTAssertEqual(try plain.save(document(), from: source, folder: nil, last: path), path)
    }

    func testTheCopyFollowsTheSidebar() throws {
        let first = try plain.save(document(), from: source, folder: nil, last: nil)
        let moved = try XCTUnwrap(try plain.move(first, toFolder: "Attention"))
        XCTAssertEqual(moved, "Attention/" + first)
        XCTAssertTrue(exists(moved + "/paper.pdf")); XCTAssertFalse(exists(first))
        XCTAssertEqual(try plain.move(moved, toFolder: "Attention"), moved)
        // Something with that name is in the way.
        let other = try plain.save(document("2401.00002"), from: source, folder: nil, last: nil)
        XCTAssertEqual(try plain.move(other, toFolder: "Attention"), moved + " (2)")
        XCTAssertNil(try plain.move("gone", toFolder: "Attention"))
        // A save after a move in the sidebar that could not be followed at the time.
        XCTAssertEqual(try plain.save(document(), from: source, folder: "New", last: moved), "New/" + first)
    }

    func testRenamedFolders() throws {
        let path = try plain.save(document(), from: source, folder: "ai", last: nil)
        try Data().write(to: plain.root.appendingPathComponent("ai/mine.txt"))
        XCTAssertTrue(try plain.renameFolder("ai", to: "AI"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: plain.root.path).filter { !$0.hasPrefix(".") }, ["AI"])
        XCTAssertTrue(try plain.renameFolder("AI", to: "Agents"))
        XCTAssertTrue(exists("Agents/mine.txt"))
        XCTAssertEqual(PlainFolder.renamed(path, folder: "ai", to: "Agents"), path.replacingOccurrences(of: "ai/", with: "Agents/"))
        XCTAssertFalse(try plain.renameFolder("nothing", to: "x"))
        try fm.createDirectory(at: plain.root.appendingPathComponent("Taken"), withIntermediateDirectories: true)
        XCTAssertFalse(try plain.renameFolder("Agents", to: "Taken"))
        // Only empty folders go.
        plain.removeIfEmpty(folder: "Agents"); XCTAssertTrue(exists("Agents"))
        try Data().write(to: plain.root.appendingPathComponent("Taken/.DS_Store"))
        plain.removeIfEmpty(folder: "Taken"); XCTAssertFalse(exists("Taken"))
    }

    func testLateFigures() throws {
        let path = try plain.save(document(), from: source, folder: nil, last: nil)
        try Data("late".utf8).write(to: source.appendingPathComponent("figures/f2.png"))
        try plain.addFigures(["figures/f2.png"], to: path, from: source)
        XCTAssertTrue(exists(path + "/figures/f2.png"))
        try plain.addFigures(["figures/f2.png"], to: "nowhere", from: source)
        XCTAssertFalse(exists("nowhere"))
    }

    /// The vault's own names do not change with the app's language.
    func testVaultNamesStay() throws {
        let vault = base.appendingPathComponent("vault")
        try fm.createDirectory(at: vault, withIntermediateDirectories: true)
        try document().save(to: source)
        let result = try VaultExporter.export(document: document(), paperDirectory: source, config: VaultConfig(vaultRoot: vault))
        XCTAssertEqual(result.markdownURL.lastPathComponent, "번역.md")
        let text = try String(contentsOf: result.markdownURL, encoding: .utf8)
        for name in ["제목:", "번역완료:", "## 초록", "![[11_Translations/"] { XCTAssertTrue(text.contains(name), name) }
        XCTAssertTrue(try String(contentsOf: result.noteURL, encoding: .utf8).contains("읽기상태: \"pending\""))
    }
}
