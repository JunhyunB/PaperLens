import XCTest
import JavaScriptCore
import WebKit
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

    /// A script that does not parse does nothing at all, and nobody is told: pages then stay in English.
    func testPageScriptsParse() throws {
        let context = try XCTUnwrap(JSContext())
        func problem(_ script: String) -> String? {
            context.exception = nil
            context.setObject(script, forKeyedSubscript: "script" as NSString)
            context.evaluateScript("new Function(script)")
            return context.exception?.toString()
        }
        XCTAssertNotNil(problem("(() => { let a = 1; function a() {} })()"), "the check itself works")
        XCTAssertNil(problem(try WebPageScript.source()))
        let root = try ReaderBundle.resourceURL()
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where name.hasSuffix(".js") {
            XCTAssertNil(problem(try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)), name)
        }
    }

    /// Pictures in the text stay on the page, also when the model leaves out their token.
    @MainActor
    func testPicturesStayWithoutTheirToken() async throws {
        let dot = "data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA="
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        web.loadHTMLString("""
        <body><article><p id=a><img src="\(dot)"> Look at the picture before these words.</p>
        <p id=b>These words have a link with a picture <a href="#"><img src="\(dot)"></a> in the middle of them.</p>
        <p id=c>The pic<img src="\(dot)">ture stands inside a word of this sentence here.</p>
        <p id=d>The <b>w</b>ord with a bold letter, and a picture <img src="\(dot)"> after that.</p></article></body>
        """, baseURL: nil)
        for _ in 0..<100 where web.isLoading { try await Task.sleep(nanoseconds: 50_000_000) }
        _ = try await web.evaluateJavaScript(WebPageScript.source() + "\n;true")
        let extracted = try await web.evaluateJavaScript("window.__paperlens.extract()") as? String
        let units = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(XCTUnwrap(extracted).utf8)) as? [String: Any])?["units"] as? [[String: Any]])
        let keys = units.compactMap { $0["key"] as? String }
        XCTAssertEqual(keys, ["⟦m1⟧ Look at the picture before these words.", "These words have a link with a picture ⟦m1⟧ in the middle of them.",
                              "The pic⟦m1⟧ture stands inside a word of this sentence here.", "The word with a bold letter, and a picture ⟦m3⟧ after that."])
        func put(_ texts: [String: String]) async throws -> String {
            let map = texts.mapValues { ["id": "p1", "s": [["ko": $0, "src": "", "sids": [0]]]] as [String: Any] }
            let json = String(decoding: try JSONSerialization.data(withJSONObject: map), as: UTF8.self)
            _ = try await web.evaluateJavaScript("window.__paperlens.setTranslations(\(json)); true")
            return try await web.evaluateJavaScript("[...document.querySelectorAll('article p')].map(p => p.innerHTML.replace(/<img[^>]*>/g, '#').replace(/<[^>]*>/g, '').trim()).join('\\n')") as? String ?? ""
        }
        // The last one as a page read by 0.0.7 has it: its key is without the picture.
        let shown = try await put([keys[0]: "가 나", keys[1]: "다 라", keys[2]: "마 ⟦m1⟧ 바", "The word with a bold letter, and a picture after that.": "사 아"])
        XCTAssertEqual(shown, "#가 나\n다 라#\n마 # 바\n사 아#")
        _ = try await web.evaluateJavaScript("window.__paperlens.setMode('original'); true")
        let back = try await web.evaluateJavaScript("document.querySelectorAll('article img').length + ' ' + document.querySelectorAll('a img').length") as? String
        XCTAssertEqual(back, "4 1")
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
