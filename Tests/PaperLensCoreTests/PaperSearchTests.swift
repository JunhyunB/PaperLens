import XCTest
@testable import PaperLensCore

final class PaperSearchTests: XCTestCase {
    /// Paragraphs as (source sentences, translated sentences); one translated sentence per source sentence.
    private func paper(_ id: String, _ title: String, ko: String? = nil, authors: [String] = [], folder: String? = nil,
                       _ paragraphs: [([String], [String])] = [], notes: PaperNotes = PaperNotes(), at date: Date = Date(timeIntervalSince1970: 0)) -> SearchPaper {
        var done: [String: TranslatedParagraph] = [:]
        func add(_ pid: String, _ lines: [String]) {
            guard !lines.isEmpty else { return }
            done[pid] = TranslatedParagraph(paragraphId: pid, sourceHash: "", status: .done, alignment: .sentence,
                                            sentences: lines.enumerated().map { TranslatedSentence(src: ["\(pid)-s\($0.offset + 1)"], ko: $0.element) },
                                            provider: "t", model: nil, promptVersion: "1", updatedAt: date)
        }
        func paragraph(_ pid: String, _ lines: [String]) -> Paragraph {
            Paragraph(id: pid, sentences: lines.enumerated().map { Sentence(id: "\(pid)-s\($0.offset + 1)", text: $0.element) })
        }
        add("p1", ko.map { [$0] } ?? [])
        let blocks = paragraphs.enumerated().map { i, p -> Block in
            add("p\(i + 2)", p.1)
            return .paragraph(paragraph("p\(i + 2)", p.0))
        }
        let paper = Paper(id: id, source: .arxivHTML, arxivId: id, title: paragraph("p1", [title]), authors: authors, abstract: nil,
                          sections: [Section(id: "s", level: 1, blocks: blocks)], inlineMath: ["m1": "\\alpha_1"],
                          meta: PaperMeta(fetchedAt: Date(timeIntervalSince1970: 0), extractorVersion: "t"))
        return SearchPaper(id: id, title: title, folder: folder, document: PaperDocument(paper: paper, translation: Translation(paragraphs: done)), notes: notes)
    }

    private func find(_ text: String, _ papers: [SearchPaper], _ search: PaperSearch = PaperSearch()) async throws -> (content: SearchResults, names: SearchResults) {
        await search.find(try XCTUnwrap(SearchQuery(text)), in: papers)
    }

    private func shown(_ parts: [SearchPart]) -> String { parts.map { $0.marked ? "[\($0.text)]" : $0.text }.joined() }

    func testContentAndTitleAreSeparate() async throws {
        let papers = [paper("1", "Machine Unlearning", ko: "기계 언러닝", authors: ["Chris Olah"], folder: "언러닝", [(["It forgets."], ["잊는다."])]),
                      paper("2", "Circuits", [(["We test unlearning.", "It works."], ["언러닝을 시험한다.", "된다."])])]
        let found = try await find("언러닝", papers)
        XCTAssertEqual(found.content.papers.map(\.id), ["2"], "a title or a folder is not content")
        XCTAssertEqual(found.content.papers[0].hits.map(\.sentenceIDs), [["p2-s1"]])
        XCTAssertEqual(found.names.papers.map(\.id), ["1"])
        XCTAssertEqual(found.names.papers[0].reason, "기계 언러닝", "the title alone does not show why")
        let names = try await find("olah", papers).names
        XCTAssertEqual(names.papers.map(\.reason), ["Chris Olah"])
        let title = try await find("UNLEARNING", papers).names
        XCTAssertNil(title.papers[0].reason)
        XCTAssertEqual(shown(title.parts(title.papers[0].title)), "Machine [Unlearning]")
    }

    func testHangulIsFoundWhileItIsTyped() async throws {
        let papers = [paper("1", "T", [(["a"], ["뉴런의 과제를 푼 언러닝 모델"])])]
        XCTAssertNil(SearchQuery("ㅇ"), "one consonant is not a word yet")
        XCTAssertNil(SearchQuery("  "))
        XCTAssertNil(SearchQuery("u"))
        for typed in ["어", "언", "언ㄹ", "언러", "언런", "언러니", "언러닝", "뉴런 고", "뉴런 과", "뉴런 곶", "뉴런 과제"] {
            let content = try await find(typed, papers).content
            XCTAssertEqual(content.papers.count, typed == "뉴런 곶" ? 0 : 1, typed)
        }
        let content = try await find("언런", papers).content
        XCTAssertEqual(shown(content.parts(content.papers[0].hits[0].text)), "뉴런의 과제를 푼 [언러닝] 모델")
        let decomposed = "언러닝".decomposedStringWithCanonicalMapping
        let same = try await find(decomposed, papers).content
        XCTAssertEqual(same.papers.count, 1)
    }

    func testWordsMayBeApartAndShortOnesStartAWord() async throws {
        let papers = [paper("1", "T", [(["Psychology of choices.", "The naïve head \u{2018}attends\u{2019}."], ["심리학.", "단순한 head가 본다."])])]
        let apart = try await find("head psych", papers).content
        XCTAssertEqual(apart.papers.first?.hits.count, 1, "two sentences of one paragraph")
        let short = try await find("cho", papers).content
        XCTAssertEqual(shown(short.parts("Psychology of choices.")), "Psychology of [cho]ices.")
        let accents = try await find("naive 'attends'", papers).content
        XCTAssertEqual(shown(accents.parts(try XCTUnwrap(accents.papers.first?.hits.first?.text))), "The [naïve] head [‘attends’].")
        let missing = try await find("head nowhere", papers).content
        XCTAssertTrue(missing.papers.isEmpty)
    }

    func testTheTranslatedSentenceIsShownAndMathIsReadable() async throws {
        let papers = [paper("1", "T", [(["A probe uses ⟦m1⟧."], ["probe는 ⟦m1⟧을 쓴다."]), (["Only probe here."], [])])]
        let content = try await find("probe", papers).content
        XCTAssertEqual(content.papers[0].hits.map(\.text), ["probe는 α₁을 쓴다.", "Only probe here."])
        let math = try await find("α1", papers).content
        XCTAssertEqual(math.papers[0].hits.count, 1)
    }

    func testNotesComeFirstAndChangesAreSeen() async throws {
        let search = PaperSearch()
        let much = paper("1", "A", [(["ablation"], []), (["ablation"], [])])
        var other = paper("2", "B", [(["nothing"], [])])
        let before = try await find("ablation", [much, other], search).content
        XCTAssertEqual(before.papers.map(\.id), ["1"])
        let anchor = NoteAnchor(paragraphID: "p2", sentenceIDs: ["p2-s1"], quote: "", source: "")
        other.notes.memos = [Memo(id: "m", anchor: anchor, text: "ablation 다시 볼 것")]
        other.notes.conversations = [Conversation(id: "c", anchor: nil, messages: [ChatMessage(role: .user, text: "왜 ablation?", agent: "claude")])]
        let after = try await find("ablation", [much, other], search).content
        XCTAssertEqual(after.papers.map(\.id), ["2", "1"], "one's own notes first")
        XCTAssertEqual(after.papers[0].hits.map(\.place), [.memo, .question])
        XCTAssertEqual(after.papers[0].hits.map(\.noteID), ["m", "c"])
        XCTAssertEqual(after.papers[0].hits[0].sentenceIDs, ["p2-s1"])
        let translated = paper("2", "B", [(["nothing"], ["절제 실험"])], at: Date(timeIntervalSince1970: 9))
        let now = try await find("절제", [much, translated], search).content
        XCTAssertEqual(now.papers.map(\.id), ["2"], "a paragraph translated since the last search")
        let gone = try await find("절제", [much], search).content
        XCTAssertTrue(gone.papers.isEmpty)
    }

    func testALongBeginningIsCut() async throws {
        let text = "In a long sentence that goes on for a while the word superposition stands near the end of it."
        let content = try await find("superposition", [paper("1", "T", [([text], [])])]).content
        XCTAssertEqual(shown(content.parts(text, lead: 12)), "…the word [superposition] stands near the end of it.")
        XCTAssertEqual(shown(content.parts("superposition first", lead: 12)), "[superposition] first")
    }
}
