import XCTest
import JavaScriptCore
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

    func testPlacesAddedToLaterQuestions() throws {
        let before = paper([("p1", ["One.", "Two."]), ("p2", ["Three.", "Four."])])
        func place(_ pid: String, _ sid: String, _ quote: String) throws -> NoteAnchor { try XCTUnwrap(NoteAnchor(paper: before, paragraphID: pid, sentenceIDs: [sid], quote: quote)) }
        var c = Conversation(id: "C", anchor: try place("p1", "p1-s1", "하나"))
        c.messages = [ChatMessage(id: "q1", role: .user, text: "Q1", agent: "claude"), ChatMessage(id: "a1", role: .assistant, text: "A1", agent: "claude"),
                      ChatMessage(id: "q2", role: .user, text: "Q2", agent: "claude", quotes: [try place("p2", "p2-s1", "셋"), try place("p2", "p2-s2", "넷")]),
                      ChatMessage(id: "a2", role: .assistant, text: "A2", agent: "claude")]
        var notes = PaperNotes()
        notes.conversations = [c]
        let marks = notes.marks(in: before)
        XCTAssertEqual(marks.map(\.token), ["ask:C", "ask:C/q2/0", "ask:C/q2/1"])
        XCTAssertEqual(marks.map(\.paragraphID), ["p1", "p2", "p2"])
        XCTAssertEqual(Conversation.parts(ofQuoteID: marks[2].id).conversation, "C")
        XCTAssertEqual(Conversation.parts(ofQuoteID: marks[2].id).message, "q2")
        XCTAssertNil(Conversation.parts(ofQuoteID: marks[0].id).message)
        XCTAssertEqual(c.anchor(ofAnswer: "a1")?.quote, "하나")
        XCTAssertEqual(c.anchor(ofAnswer: "a2")?.quote, "셋", "a kept answer is about what was added to its question")

        XCTAssertEqual(notes.reanchor(in: paper([("p1", ["New."]), ("p2", ["One.", "Two."]), ("p3", ["Three.", "Four."])])), 0)
        XCTAssertEqual(notes.conversations[0].messages[2].quotes?.map(\.sentenceIDs), [["p3-s1"], ["p3-s2"]])
        XCTAssertEqual(notes.reanchor(in: paper([("p1", ["Other."])])), 1, "one question, however many of its places are gone")
        XCTAssertEqual(notes.conversations[0].messages[2].quotes?.map(\.missing), [true, true])
    }

    func testConversationsFromBeforeAddedPlacesStillOpen() throws {
        let old = #"{"id":"m","role":"user","text":"Q","agent":"claude","date":1000}"#
        XCTAssertNil(try JSONDecoder().decode(ChatMessage.self, from: Data(old.utf8)).quotes)
        let data = try JSONEncoder().encode(ChatMessage(role: .user, text: "Q", agent: "claude"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("quotes"), "nothing is written when nothing was added")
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

    // MARK: The selected words

    func testWordsAreFoundAgainWithoutSpacesAndHyphens() throws {
        let text = "In a multi-layer model the layer norm of the layer is the last layer."
        let key = NotePiece.key(text)
        func words(_ piece: String, _ before: String = "") -> String? { NotePiece.find(piece, before: before, in: key).map { String(key[$0]) } }
        XCTAssertEqual(words("multi- layer\nmodel"), "multilayermodel", "a PDF breaks lines and words")
        XCTAssertNil(words("another model"))
        XCTAssertNil(words(" - "), "nothing to look for")
        let places = NotePiece.matches("layer", in: key)
        XCTAssertEqual(places.count, 4)
        XCTAssertEqual(NotePiece.find("layer", before: "model the", in: key), places[1], "the one with the same words before it")
        XCTAssertEqual(NotePiece.find("layer", before: "is the last", in: key), places[3])
        XCTAssertEqual(NotePiece.find("layer", before: "", in: key), places[0])
    }

    /// marks.js looks words up by the same rule: a memo made in the reader is found in the PDF, and the other way round.
    func testScriptAndAppFindTheSamePlace() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var window = {};")
        context.evaluateScript(try String(contentsOf: ReaderBundle.resourceURL().appendingPathComponent("marks.js"), encoding: .utf8))
        XCTAssertNil(context.exception)
        let texts = ["In a multi-layer model the layer norm of the layer is the last layer.", "층(layer)의 층별 층 정규화와 층 사이의 연결", "aaaa aaa"]
        for text in texts {
            let key = NotePiece.key(text)
            XCTAssertEqual(context.objectForKeyedSubscript("window").forProperty("__plMarks").invokeMethod("key", withArguments: [text]).toString(), String(key))
            for (words, before) in [("layer", "model the"), ("층", "층별"), ("층 사이", "와"), ("aa", "aaa"), ("none", ""), ("lay-er", "")] {
                let js = context.objectForKeyedSubscript("window").forProperty("__plMarks").invokeMethod("find", withArguments: [["key": String(key)], ["text": words, "before": before]])
                let place = NotePiece.find(words, before: before, in: key)
                XCTAssertEqual(js?.isNull == true ? nil : js?.toArray() as? [Int], place.map { [$0.lowerBound, $0.upperBound] }, "\(words) in \(text)")
            }
        }
    }

    /// A click on words with several marks opens a memo first, and the next one with every further click; pages and PDFs agree.
    func testClicksGoRoundTheMarksOnTheSameWords() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var window = {};")
        context.evaluateScript(try String(contentsOf: ReaderBundle.resourceURL().appendingPathComponent("marks.js"), encoding: .utf8))
        let here = ["ask:q", "memo:a", "memo:b"]
        for (open, want) in [(nil, "memo:a"), ("memo:a", "memo:b"), ("memo:b", "ask:q"), ("ask:q", "memo:a"), ("memo:elsewhere", "memo:a")] as [(String?, String)] {
            XCTAssertEqual(PaperNotes.Mark.next(here, after: open), want)
            let js = context.objectForKeyedSubscript("window").forProperty("__plMarks").invokeMethod("next", withArguments: [here, open ?? NSNull()])
            XCTAssertEqual(js?.toString(), want)
        }
        XCTAssertNil(PaperNotes.Mark.next([], after: "memo:a"))
        XCTAssertEqual(PaperNotes.Mark.next(["ask:q"], after: "ask:q"), "ask:q")
    }

    /// Where a memo and a question share words, each has half of the height; the ends of a mark are where no more of it follows.
    func testHighlighterIsCutWhereMarksMeet() {
        func line(_ x: CGFloat, _ w: CGFloat, y: CGFloat = 100, page: Int = 0) -> PageRect { PageRect(page: page, rect: CGRect(x: x, y: y, width: w, height: 10)) }
        let memo = [line(50, 100), line(10, 40, y: 86)], ask = [line(120, 80), line(0, 20, y: 72), line(120, 80, page: 1)]
        let upper = MarkBand.cut(memo, shared: ask, part: .upper)
        XCTAssertEqual(upper.map(\.part), [.whole, .upper, .whole])
        XCTAssertEqual(upper.map(\.rect.minX), [50, 120, 10])
        XCTAssertEqual(upper.map(\.rect.maxX), [120, 150, 50])
        XCTAssertEqual(upper.map(\.start), [true, false, true])
        XCTAssertEqual(upper.map(\.end), [false, true, true])
        let lower = MarkBand.cut(ask, shared: memo, part: .lower)
        XCTAssertEqual(lower.map(\.part), [.lower, .whole, .whole, .whole])
        XCTAssertEqual(lower.map(\.start), [true, false, true, true])
        XCTAssertEqual(MarkBand.cut(memo, shared: [], part: .upper).map(\.part), [.whole, .whole])
        XCTAssertEqual(MarkBand.cut(memo, shared: memo, part: .upper).map(\.part), [.upper, .upper])
        XCTAssertEqual(MarkBand.cut([], shared: memo, part: .upper), [])
    }

    func testSelectedWordsMoveWithTheirParagraphs() throws {
        let before = paper([("p1", ["One.", "Two."]), ("p2", ["Three."]), ("p3", ["Four."])])
        let anchor = try XCTUnwrap(NoteAnchor(paper: before, paragraphID: "p1", sentenceIDs: ["p1-s2"], quote: "wo. Thr Fo", pieces: [
            NotePiece(paragraphID: "p1", side: .src, text: "wo.", before: "One.T"), NotePiece(paragraphID: "p2", side: .src, text: "Thr"),
            NotePiece(paragraphID: "p3", side: .src, text: "Fo"), NotePiece(paragraphID: "p3", side: .src, text: " - "), NotePiece(paragraphID: "gone", side: .src, text: "x")]))
        XCTAssertEqual(anchor.pieces?.map(\.text), ["wo.", "Thr", "Fo"], "only words of paragraphs that exist")
        var notes = PaperNotes()
        notes.memos = [Memo(anchor: anchor, text: "memo")]
        XCTAssertEqual(notes.marks(in: before).first?.pieces, anchor.pieces)
        let after = paper([("p1", ["New."]), ("p2", ["One.", "Two."]), ("p3", ["Three."]), ("p4", ["Four, changed."])])
        XCTAssertEqual(notes.reanchor(in: after), 0)
        XCTAssertEqual(notes.memos[0].anchor?.pieces?.map(\.paragraphID), ["p2", "p3"], "a piece whose paragraph changed is dropped")
    }

    func testMemosFromBeforeSelectedWordsStillOpen() throws {
        let p = paper([("p1", ["One.", "Two."])])
        let old = #"{"paragraphID":"p1","sentenceIDs":["p1-s2"],"quote":"둘","source":"Two."}"#
        var notes = PaperNotes()
        notes.memos = [Memo(anchor: try JSONDecoder().decode(NoteAnchor.self, from: Data(old.utf8)), text: "old"),
                       Memo(anchor: NoteAnchor(paper: p, paragraphID: "p1", sentenceIDs: ["p1-s1"], quote: ""), text: "whole sentence")]
        let marks = notes.marks(in: p)
        XCTAssertEqual(marks.map(\.pieces), [[NotePiece(paragraphID: "p1", side: nil, text: "둘")], []], "the quote is looked for on both sides")
        XCTAssertEqual(marks.map(\.indexes), [[1], [0]])
    }

    func testPiecesFromAPageAreKeptShort() {
        let long = String(repeating: "가", count: 5000)
        let many = (0..<100).map { ["paragraphID": "p\($0)", "side": "ko", "text": long, "before": long] as [String: Any] }
        let list = NotePiece.list(many)
        XCTAssertEqual(list.count, 40)
        XCTAssertEqual(list[0].text.count, 2000)
        XCTAssertEqual(list[0].before.count, 24)
        XCTAssertEqual(NotePiece.list([["paragraphID": long, "text": "a"], ["text": "a"], ["paragraphID": "p1"], ["paragraphID": "p1", "side": "?", "text": "a"]]),
                       [NotePiece(paragraphID: "p1", side: nil, text: "a")])
        XCTAssertEqual(NotePiece.list("nonsense"), [])
    }

    func testPlainAndLatexText() {
        XCTAssertEqual(PaperText.plain("행렬 ⟦m1⟧은 ⟦m9⟧대각", inlineMath: ["m1": "\\Sigma"]), "행렬 Σ은 대각")
        XCTAssertEqual(PaperText.latex("행렬 ⟦m1⟧", inlineMath: ["m1": "\\Sigma"]), "행렬 $\\Sigma$")
    }
}
