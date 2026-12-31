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

    private static let article = """
    <body style="margin:0"><article><h1>A page</h1>
    <p>The first paragraph tells what was measured, and on whom.</p>
    <figure><a href="#"><img alt="A linked one" src="DOT" style="width:300px;height:200px"></a><figcaption>Figure 1: A figure that is a link.</figcaption></figure>
    <p>The second paragraph stands before a drawing without a figure around it.</p>
    <div><svg width="500" height="300"><rect width="400" height="200" fill="navy"/><text y="250">54% of people</text><text y="280">Figure 2:</text><text x="80" y="280">Drawn with its caption.</text>
    <g style="visibility:hidden"><text>a closed menu</text></g></svg></div>
    <p>The third paragraph stands before a picture that says nothing about itself.</p>
    <img src="DOT" style="width:300px;height:200px">
    <p>And here is the face of the author.</p><img src="DOT" style="width:130px;height:130px">
    <nav><figure><img src="DOT" style="width:300px;height:200px"></figure></nav></article></body>
    """.replacingOccurrences(of: "DOT", with: "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")

    /// A video takes figures that are links and drawings without a figure around them; the viewer opens neither.
    @MainActor
    func testFiguresForAVideo() async throws {
        let dir = try tempDir(), page = dir.appendingPathComponent("page.html"), out = dir.appendingPathComponent("out")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Self.article.write(to: page, atomically: true, encoding: .utf8)
        let session = WebPageSession()
        try await session.load(page, settle: 0.2)
        let seen = try await PagePictureFiles(session.webView, page: page).list, all = try await PagePictureFiles(session.webView, page: page, all: true).list
        XCTAssertEqual(seen.map(\.files.count), [1, 1], "the picture alone and the face")
        XCTAssertNil(seen.first?.words)
        XCTAssertEqual(all.map(\.files.count), [1, 0, 1])
        XCTAssertEqual(all.first?.shown, "Figure 1: A figure that is a link.")
        XCTAssertEqual(all.map(\.words), ["A linked one", "54% of people Figure 2: Drawn with its caption.", ""])
        XCTAssertEqual(all.last?.after, "The third paragraph stands before a picture that says nothing about itself.")

        let paper = Paper(id: "web-1", source: .web, arxivId: nil, title: Paragraph(id: "p0", sentences: [Sentence(id: "p0-s1", text: "A page")]), authors: [], abstract: nil, sections: [],
                          inlineMath: [:], meta: PaperMeta(extractorVersion: "t", sourceURL: "https://www.example.com/a"))
        let taken = try await PagePictureFiles.take(from: page, paper: PaperDocument(paper: paper, translation: Translation()), into: out)
        XCTAssertEqual(taken.paper.figures.map(\.label), ["Figure 1", "Figure 2", nil])
        XCTAssertEqual(taken.paper.figures.map { $0.caption?.text.prefix(17) }, ["Figure 1: A figur", "Figure 2: Drawn w", "[no caption; it f"])
        XCTAssertEqual(try taken.paper.figures.flatMap(\.images).map { String(decoding: try Data(contentsOf: out.appendingPathComponent($0)).prefix(4), as: UTF8.self) }, ["GIF8", "%PDF", "GIF8"])
        XCTAssertTrue(Storyboard.numbers(of: taken.paper).contains(54), "a number in a drawing is a number of the article")

        let subject = FilmRenderer.Subject(paper: paper, figures: taken, base: out)
        XCTAssertEqual(subject.by, "example.com")
        XCTAssertEqual(subject.of, "글의")
    }

    func testFiguresAreTakenFromAllOverTheText() {
        func figures(_ labels: [String?]) -> [Figure] { labels.enumerated().map { Figure(id: "web\($0.offset + 1)", images: [], caption: nil, label: $0.element) } }
        XCTAssertEqual(PagePictureFiles.spread(figures([nil, "Figure 1", nil]), 20).count, 3)
        XCTAssertEqual(PagePictureFiles.spread(figures((1...60).map { "Figure \($0)" }), 3).map(\.id), ["web1", "web21", "web41"])
        // Those with a number go first, and all stay in their order.
        XCTAssertEqual(PagePictureFiles.spread(figures([nil, nil, "Figure 1", nil, nil, "Figure 2"]), 4).map(\.id), ["web1", "web3", "web4", "web6"])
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

    /// A page as the app has it: with its script, the keys it reads, and a way to put translations in.
    @MainActor
    private final class Page {
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        init(_ body: String) async throws {
            web.loadHTMLString("<body>\(body)</body>", baseURL: nil)
            for _ in 0..<100 where web.isLoading { try await Task.sleep(nanoseconds: 50_000_000) }
            _ = try await web.evaluateJavaScript(WebPageScript.source() + "\n;true")
        }

        func ask(_ script: String) async throws -> String { try await web.evaluateJavaScript(script) as? String ?? "" }

        func units() async throws -> [(key: String, tag: String, hidden: Bool)] {
            let object = try JSONSerialization.jsonObject(with: Data(try await ask("window.__paperlens.extract()").utf8)) as? [String: Any]
            return (object?["units"] as? [[String: Any]] ?? []).map { ($0["key"] as? String ?? "", $0["tag"] as? String ?? "", $0["hidden"] as? Bool ?? false) }
        }

        func put(_ texts: [String: String]) async throws {
            var n = 0
            let map = texts.mapValues { text -> [String: Any] in n += 1; return ["id": "p\(n)", "s": [["ko": text, "src": "", "sids": [0]]]] }
            _ = try await web.evaluateJavaScript("window.__paperlens.setTranslations(\(String(decoding: try JSONSerialization.data(withJSONObject: map), as: UTF8.self))); true")
        }

        /// Every text put back as its own translation: nothing on the page may change.
        func putBack() async throws { try await put(Dictionary(try await units().map { ($0.key, $0.key) }, uniquingKeysWith: { a, _ in a })) }

        func original() async throws { _ = try await web.evaluateJavaScript("window.__paperlens.setMode('original'); true") }
    }

    /// A footnote as in the articles of Distill and Transformer Circuits: the element shows its number, a closed box in its
    /// shadow tree has the words, and the list at the end is copied from the elements again whenever one of them changes.
    private static let notes = """
    <article><p id=a>One <a href="#1">expert</a> is left alone<d-footnote>It is the <i>shared</i> one.</d-footnote> on every token. It costs a nat<d-footnote><span class=chart style="display:block"><svg width=80 height=40></svg><b>Tuned</b><b>Linear</b></span><small>Both probes read the same years.</small></d-footnote>.</p>
    <ol id=list></ol></article>
    <script>
    const list = () => { document.querySelector('#list').innerHTML = [...document.querySelectorAll('d-footnote')].map(n => '<li>' + n.innerHTML + '</li>').join(''); };
    customElements.define('d-footnote', class extends HTMLElement {
      constructor() { super(); this.attachShadow({ mode: 'open' }).innerHTML = '<div style="display:none"><slot></slot></div><sup>1</sup>'; new MutationObserver(list).observe(this, { childList: true, characterData: true, subtree: true }); }
    });
    list();
    </script>
    """

    @MainActor
    func testFootnotesStayAndAreTranslatedOnTheirOwn() async throws {
        let page = try await Page(Self.notes)
        let keys = try await page.units().map(\.key)
        XCTAssertEqual(keys.first, "One ⟦m1⟧expert⟦m2⟧ is left alone⟦m3⟧ on every token. It costs a nat⟦m4⟧.")
        XCTAssertTrue(keys.contains("It is the ⟦m1⟧shared⟦m2⟧ one.") && keys.contains("⟦m1⟧Both probes read the same years.⟦m2⟧"), "\(keys)")

        // The paragraph first, its note later: a translated paragraph is still searched for notes.
        try await page.put([keys[0]: "모든 token에서 ⟦m1⟧전문가⟦m2⟧ 하나는 그대로 둔다⟦m3⟧. 1 nat이 든다⟦m4⟧."])
        try await page.put(["It is the ⟦m1⟧shared⟦m2⟧ one.": "⟦m1⟧공유⟦m2⟧ 전문가이다."])
        let shown = "document.querySelector('#a').innerText.replace(/\\s+/g, ' ') + '|' + document.querySelectorAll('#a a').length + '|' + document.querySelector('#a d-footnote').textContent"
        let text = try await page.ask(shown)
        XCTAssertTrue(text.hasSuffix("|1|공유 전문가이다."), text)
        let list = "[...document.querySelectorAll('#list li')].map(l => l.textContent + ' ' + l.querySelectorAll('svg').length).join('|')"
        let listed = try await page.ask(list)
        XCTAssertEqual(listed, "공유 전문가이다. 0|TunedLinearBoth probes read the same years. 1")

        try await page.original()
        try await Task.sleep(nanoseconds: 100_000_000)
        let back = try await page.ask("document.querySelectorAll('#a d-footnote, #a a, #a svg').length + ' ' + document.querySelector('#list').textContent")
        XCTAssertEqual(back, "4 It is the shared one.TunedLinearBoth probes read the same years.")
    }

    /// 0.0.7 and 0.0.8 read the words of a note into the paragraph and dropped its element. What they left in a library still
    /// fits the page, and the notes with their pictures are back.
    @MainActor
    func testOldTranslationsKeepTheFootnotes() async throws {
        let words = "One expert is left aloneIt is the shared one. on every token. It costs a nat"
        for key in [words + "TunedLinearBoth probes read the same years..", words + "⟦m9⟧TunedLinearBoth probes read the same years.."] {
            let page = try await Page(Self.notes)
            try await page.put([key: key.contains("⟦m9⟧") ? "가 나 ⟦m9⟧다 라." : "가 나 다 라."])
            let shown = try await page.ask("document.querySelector('#a').innerHTML.replace(/<d-footnote.*?<\\/d-footnote>/g, '#').replace(/<[^>]*>/g, '') + ' ' + document.querySelectorAll('#a > d-footnote').length + ' ' + document.querySelectorAll('#a > d-footnote svg').length")
            XCTAssertEqual(shown, "가 나 다 라.## 2 1", key)
        }
    }

    /// A page keeps labels for its figures in the caption, where nobody sees them. They are not words of the caption, and the
    /// scripts of the page still find them after the translation.
    @MainActor
    func testHiddenWordsAreNotPartOfTheText() async throws {
        let page = try await Page("""
        <article><figure><svg width=300 height=200></svg><figcaption><b>Figure 1:</b> Most people need hundreds of neurons.<span hidden data-key=people>({count} people)</span><span hidden data-key=note>No spike at the year</span></figcaption></figure>
        <figure><svg width=300 height=200></svg><figcaption>The rank is <span class=katex><span style="position:absolute;width:1px;height:1px;overflow:hidden"><math><semantics><mi>r</mi><annotation encoding="application/x-tex">r_1</annotation></semantics></math></span><span aria-hidden=true>r</span></span> here.</figcaption></figure>
        <p id=b>We drive at <span class=mph style="display:none">sixty miles</span><span>ninety kilometers</span> an hour, <label for=c>as noted</label><input type=checkbox id=c><span style="display:none">The limit was raised in the spring of that year.</span> before.</p></article>
        """)
        let units = try await page.units()
        XCTAssertEqual(units.map(\.key), ["⟦m1⟧Figure 1:⟦m2⟧ Most people need hundreds of neurons.", "The rank is ⟦m1⟧ here.",
                                          "We drive at ⟦m1⟧ninety kilometers⟦m2⟧ an hour, ⟦m3⟧as noted⟦m4⟧⟦m5⟧ before.",
                                          "The limit was raised in the spring of that year."])
        XCTAssertEqual(units.map(\.hidden), [false, false, false, true], "a hidden sentence comes last, a label not at all")
        try await page.put([units[0].key: "⟦m1⟧그림 1:⟦m2⟧ 대부분은 뉴런 수백 개가 필요하다.", units[2].key: "전에는 ⟦m3⟧적은 대로⟦m4⟧⟦m5⟧ 시속 ⟦m1⟧90km⟦m2⟧였다."])
        let labels = try await page.ask("[...document.querySelectorAll('figcaption [data-key]')].map(n => n.textContent).join('|') + '|' + document.querySelector('figcaption').innerText")
        XCTAssertEqual(labels, "({count} people)|No spike at the year|그림 1: 대부분은 뉴런 수백 개가 필요하다.")
        // "input:checked + span" still opens the note.
        let beside = try await page.ask("document.querySelector('#c').nextElementSibling.textContent + '|' + document.querySelector('#b').innerText + '|' + document.querySelectorAll('.mph').length")
        XCTAssertEqual(beside, "The limit was raised in the spring of that year.|전에는 적은 대로 시속 90km였다.|1")
        let captions = try await page.ask("JSON.parse(window.__paperlens.pictures()).map(p => p.shown + Object.values(p.math)).join('|')")
        XCTAssertEqual(captions, "그림 1: 대부분은 뉴런 수백 개가 필요하다.|The rank is ⟦w1⟧ here.r_1")
    }

    /// Whatever touches: links, buttons, items of a list in one line, blocks side by side and tables made of spans all stay.
    @MainActor
    func testNothingOnThePageIsLost() async throws {
        let cells = (1...40).map { "<span style='display:inline-block'><span>\($0)%</span><span>word</span></span>" }.joined()
        let page = try await Page("""
        <article><p>The <b>S</b>parse <a href="#">autoencoder</a>s and <em>neuron</em>s of one <a href="#">model</a>are here.</p>
        <div class=row><button>Play</button><button>Pause</button><button>Stop now</button></div>
        <ul><li style="display:inline"><a href="#">First thing</a></li><li style="display:inline"><a href="#">Second thing</a></li></ul>
        <div><div style="display:inline-block"><b>Input:</b> graphs with labels</div><div style="display:inline-block"><svg width=50 height=50></svg><b>Output:</b> labels for all</div></div>
        <a href="#"><h3>A card with a title</h3><p>What the card is about.</p></a>
        <header><h2>Many authors here</h2> <button id=more>Show all authors</button></header>
        <div>\(cells)</div><div id=name><b>G</b>eorgios <b>P</b>anas</div>
        <p id=passage><span>Ter</span><span style="background:orange">cent</span><span>enary of the birth of a president of the country</span></p></article>
        """)
        let count = "['a', 'b', 'em', 'button', 'li', 'h3', 'svg', 'article span:not(.pl-s):not(.pl-run)'].map(q => document.querySelectorAll(q).length).join(' ')"
        let before = try await page.ask(count), words = try await page.ask("document.body.innerText")
        let keys = try await page.units().map(\.key)
        XCTAssertEqual(keys.first, "The Sparse ⟦m3⟧autoencoder⟦m4⟧s and ⟦m5⟧neuron⟦m6⟧s of one ⟦m7⟧model⟦m8⟧are here.")
        XCTAssertTrue(["⟦m1⟧Play⟦m2⟧⟦m3⟧Pause⟦m4⟧⟦m5⟧Stop now⟦m6⟧", "First thing", "Second thing", "A card with a title", "What the card is about."].allSatisfy(keys.contains), "\(keys)")
        XCTAssertFalse(keys.contains { $0.contains("cent") || $0.contains("40%") }, "words coloured in pieces and tables of spans are left alone")
        try await page.putBack()
        let after = try await page.ask(count), still = try await page.ask("document.body.innerText")
        XCTAssertEqual(after, before)
        XCTAssertEqual(still, words)
        // A name is the same in the translation: then even the bold letters stay. In a sentence they go, and nothing else does.
        try await page.put([keys[0]: "⟦m7⟧모델⟦m8⟧ 하나의 희소 ⟦m3⟧오토인코더⟦m4⟧와 ⟦m5⟧뉴런⟦m6⟧이 여기 있다."])
        let names = try await page.ask("document.querySelector('#name').innerHTML + '|' + document.querySelector('article p').innerHTML.replace(/<span[^>]*>|<\\/span>/g, '')")
        XCTAssertEqual(names, "<b>G</b>eorgios <b>P</b>anas|<a href=\"#\">모델</a> 하나의 희소 <a href=\"#\">오토인코더</a>와 <em>뉴런</em>이 여기 있다.")
        let plain = try await page.ask("document.querySelector('header > #more') ? 'yes' : 'no'")
        XCTAssertEqual(plain, "yes", "no element of ours between a site's own")
        try await page.original()
        let back = try await page.ask(count)
        XCTAssertEqual(back, before)
    }
}
