import XCTest
@testable import PaperLensCore

final class PaperNotesTests: XCTestCase {
    private func paper(_ paragraphs: [(String, [String])]) -> Paper {
        let blocks = paragraphs.map { id, s in
            Block.paragraph(Paragraph(id: id, sentences: s.enumerated().map { Sentence(id: "\(id)-s\($0.offset + 1)", text: $0.element) }))
        }
        return Paper(id: "t", source: .web, arxivId: nil, title: Paragraph(id: "p0", sentences: [Sentence(id: "p0-s1", text: "T")]),
                     authors: [], abstract: nil, sections: [Section(id: "s", level: 1, blocks: blocks)], inlineMath: ["m1": "\\Sigma"],
                     meta: PaperMeta(extractorVersion: "t"))
    }

    func testAnchorFollowsItsTextWhenParagraphsShift() {
        let before = paper([("p1", ["One.", "Two ⟦m1⟧a link⟦m2⟧."]), ("p2", ["Three.", "Four."])])
        var notes = PaperNotes()
        notes.memos = [Memo(anchor: NoteAnchor(paper: before, paragraphID: "p1", sentenceIDs: ["p1-s2"], quote: "둘"), text: "memo")]
        notes.conversations = [Conversation(anchor: NoteAnchor(paper: before, paragraphID: "p2", sentenceIDs: ["p2-s1", "p2-s2"], quote: "셋 넷")),
                               Conversation(anchor: nil)]
        let after = paper([("p1", ["New one."]), ("p2", ["Zero.", "One.", "Two ⟦m3⟧a link⟦m4⟧."]), ("p3", ["Three.", "Changed."])])
        XCTAssertEqual(notes.reanchor(in: after), 1)
        XCTAssertEqual(notes.memos[0].anchor?.paragraphID, "p2")
        XCTAssertEqual(notes.memos[0].anchor?.sentenceIDs, ["p2-s3"])
        XCTAssertNil(notes.memos[0].anchor?.missing)
        XCTAssertEqual(notes.conversations[0].anchor?.missing, true)
        XCTAssertEqual(notes.conversations[0].anchor?.quote, "셋 넷", "a lost anchor keeps its text")
        XCTAssertEqual(notes.marks(in: after).map(\.indexes), [[2]], "lost anchors are not drawn")
        XCTAssertEqual(notes.reanchor(in: before), 0, "found again when the text comes back")
        XCTAssertEqual(notes.memos[0].anchor?.sentenceIDs, ["p1-s2"])
    }

    func testMemosComeInReadingOrder() {
        let p = paper([("p1", ["A."]), ("p2", ["B.", "C."])])
        func memo(_ pid: String, _ sid: String, _ text: String) -> Memo {
            Memo(anchor: NoteAnchor(paper: p, paragraphID: pid, sentenceIDs: [sid], quote: ""), text: text)
        }
        var notes = PaperNotes()
        notes.memos = [Memo(anchor: nil, text: "none"), memo("p2", "p2-s2", "c"), memo("p1", "p1-s1", "a"), memo("p2", "p2-s1", "b")]
        XCTAssertEqual(notes.memosInOrder(of: p).map(\.text), ["a", "b", "c", "none"])
    }

    func testFileRoundTripAndNoFileForNothing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("paperlens-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try PaperNotes().save(to: dir)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
        var notes = PaperNotes()
        notes.memos = [Memo(anchor: nil, text: "x", createdAt: Date(timeIntervalSince1970: 1000))]
        try notes.save(to: dir)
        XCTAssertEqual(PaperNotes.load(from: dir), notes)
    }

    func testPlainAndLatexText() {
        XCTAssertEqual(PaperText.plain("행렬 ⟦m1⟧은 ⟦m9⟧대각", inlineMath: ["m1": "\\Sigma"]), "행렬 Σ은 대각")
        XCTAssertEqual(PaperText.latex("행렬 ⟦m1⟧", inlineMath: ["m1": "\\Sigma"]), "행렬 $\\Sigma$")
    }
}
