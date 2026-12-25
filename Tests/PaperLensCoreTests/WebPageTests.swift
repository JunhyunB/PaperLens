import XCTest
@testable import PaperLensCore

final class WebPageTests: XCTestCase {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("paperlens-web-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func extract(_ keys: [String]) -> String {
        let units = keys.map { ["key": $0, "tag": "P"] }
        let data = try! JSONSerialization.data(withJSONObject: ["url": "https://example.com/a", "title": "A page", "units": units])
        return String(decoding: data, as: UTF8.self)
    }

    func testBuildMakesOneParagraphPerUnitAndKeepsKeys() throws {
        let dir = try tempDir()
        let url = URL(string: "https://example.com/a")!
        let keys = ["First sentence here. Second one with ⟦m1⟧a link⟦m2⟧.", "A heading"]
        let (doc, index) = try WebPageImporter.build(extractJSON: extract(keys), url: url, directory: dir)
        XCTAssertEqual(doc.paper.source, .web)
        XCTAssertEqual(doc.paper.id, WebPageImporter.paperID(for: url))
        XCTAssertEqual(index.units.map(\.key), keys)
        XCTAssertEqual(index.units.map(\.id), ["p1", "p2"])
        XCTAssertEqual(doc.paper.paragraph(id: "p1")?.sentences.count, 2)
        XCTAssertEqual(doc.paper.meta.webIndexPath, WebPageIndex.fileName)
        XCTAssertEqual(try WebPageIndex.load(from: dir), index)
    }

    func testTranslationsJSONAndReimportCarryOverByText() throws {
        let dir = try tempDir()
        let url = URL(string: "https://example.com/a")!
        var (doc, index) = try WebPageImporter.build(extractJSON: extract(["Alpha beta gamma. Delta epsilon.", "Zeta eta"]), url: url, directory: dir)
        let p1 = doc.paper.paragraph(id: "p1")!
        doc.translation.paragraphs["p1"] = TranslatedParagraph(
            paragraphId: "p1", sourceHash: Hashing.sha256(p1.text), status: .done, alignment: .sentence,
            sentences: [TranslatedSentence(src: ["p1-s1"], ko: "알파"), TranslatedSentence(src: ["p1-s2"], ko: "델타")],
            provider: "test", model: nil, promptVersion: TranslationPrompt.version)
        try doc.save(to: dir)

        let json = index.translationsJSON(document: doc)
        let map = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
        XCTAssertEqual(map.count, 1)
        let entry = try XCTUnwrap(map["Alpha beta gamma. Delta epsilon."])
        XCTAssertEqual(entry["id"] as? String, "p1")
        let sentences = try XCTUnwrap(entry["s"] as? [[String: Any]])
        XCTAssertEqual(sentences.map { $0["ko"] as? String }, ["알파", "델타"])
        XCTAssertEqual(sentences.first?["src"] as? String, "Alpha beta gamma.")
        XCTAssertEqual(sentences.map { $0["sids"] as? [Int] }, [[0], [1]])

        // The original pane gets every unit, split into its own source sentences.
        let sources = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(index.sourcesJSON(document: doc).utf8)) as? [String: [String: Any]])
        XCTAssertEqual(sources.count, 2)
        let source = try XCTUnwrap(sources["Alpha beta gamma. Delta epsilon."]?["s"] as? [[String: Any]])
        XCTAssertEqual(source.map { $0["ko"] as? String }, ["Alpha beta gamma.", "Delta epsilon."])
        XCTAssertEqual(source.map { $0["sids"] as? [Int] }, [[0], [1]])

        // The page gained a unit in front: ids shift, the translation follows its text.
        (doc, index) = try WebPageImporter.build(extractJSON: extract(["New intro text", "Alpha beta gamma. Delta epsilon.", "Zeta eta"]),
                                                  url: url, directory: dir)
        XCTAssertEqual(index.units[1].id, "p2")
        let moved = try XCTUnwrap(doc.translation.paragraphs["p2"])
        XCTAssertEqual(moved.paragraphId, "p2")
        XCTAssertEqual(moved.sentences.map(\.src), [["p2-s1"], ["p2-s2"]])
        XCTAssertNil(doc.translation.paragraphs["p1"])
        XCTAssertEqual(doc.progress.done, 1)
    }

    func testBotCheckPageIsNotAPaper() {
        XCTAssertTrue(WebPageImporter.isBotCheck(title: "Verifying your browser | OpenReview", unitCount: 5))
        XCTAssertTrue(WebPageImporter.isBotCheck(title: "Just a moment...", unitCount: 3))
        XCTAssertFalse(WebPageImporter.isBotCheck(title: "Just a moment: attention in transformers", unitCount: 240))
        XCTAssertFalse(WebPageImporter.isBotCheck(title: "Neurons as an Interpretable Basis", unitCount: 12))
    }
}
