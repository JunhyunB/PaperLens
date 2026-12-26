import XCTest
@testable import PaperLensCore

final class ImageFetcherTests: XCTestCase {
    /// Answers requests from a script: per file name, one reply after the other (the last one repeats).
    final class Server: URLProtocol {
        struct Reply { var status = 200; var type = "image/png"; var body = "picture"; var lost = false }
        nonisolated(unsafe) static var script: [String: [Reply]] = [:]
        nonisolated(unsafe) static var asked: [String: Int] = [:]
        static let lock = NSLock()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let name = request.url!.lastPathComponent
            Self.lock.lock()
            let n = Self.asked[name, default: 0]
            Self.asked[name] = n + 1
            let replies = Self.script[name] ?? [Reply(status: 404)]
            Self.lock.unlock()
            let r = replies[min(n, replies.count - 1)]
            if r.lost { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: r.status, httpVersion: nil, headerFields: ["Content-Type": r.type])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(r.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); Server.script = [:]; Server.asked = [:] }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func fetch(_ names: [String]) async -> [ImageFetcher.Failure] {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Server.self]
        let fetcher = ImageFetcher(session: URLSession(configuration: c), userAgent: "test", pauses: [0.01, 0.01, 0.01])
        return await fetcher.fetch(names.map { .init(remoteURL: URL(string: "https://example.org/\($0)")!, relativePath: "figures/\($0)") }, into: dir)
    }
    private func file(_ name: String) -> String? { try? String(contentsOf: dir.appendingPathComponent("figures/\(name)"), encoding: .utf8) }

    func testAsksAgainWhenTurnedAway() async {
        Server.script = ["a.png": [.init(lost: true), .init(status: 429), .init(type: "text/html", body: "<html>slow down"), .init()],
                         "b.png": [.init()], "gone.png": [.init(status: 404)], "down.png": [.init(status: 503)]]
        let failed = await fetch(["a.png", "b.png", "gone.png", "down.png"])
        XCTAssertEqual(file("a.png"), "picture")
        XCTAssertEqual(file("b.png"), "picture")
        XCTAssertEqual(failed.map(\.relativePath), ["figures/down.png", "figures/gone.png"])
        XCTAssertEqual(failed.map(\.reason), ["HTTP 503", "HTTP 404"])
        XCTAssertEqual(Server.asked, ["a.png": 4, "b.png": 1, "gone.png": 1, "down.png": 4])
        XCTAssertNil(file("gone.png"))
    }

    func testManyAtOnceAllArrive() async {
        let names = (0..<200).map { "f\($0).png" }
        Server.script = Dictionary(uniqueKeysWithValues: names.map { ($0, [.init()]) })
        let failed = await fetch(names)
        XCTAssertEqual(failed, [])
        XCTAssertEqual(names.filter { file($0) == nil }, [])
    }

    private func paper(_ figures: [Figure]) -> Paper {
        Paper(id: "x", source: .arxivHTML, arxivId: "2505.16831", title: Paragraph(id: "p1", sentences: []), authors: [], abstract: nil,
              sections: [Section(id: "s1", level: 1, blocks: figures.map { .figure($0) })], inlineMath: [:], meta: PaperMeta(extractorVersion: "test"))
    }
    private func figure(_ id: String, _ images: [String], _ caption: String, at source: String, svg: [String: String]? = nil) -> Figure {
        Figure(id: id, images: images, caption: Paragraph(id: id + "c", sentences: [.init(id: "s", text: caption)]), sourceId: source, svg: svg)
    }

    func testMissingFilesAreFoundOnThePage() {
        let mine = paper([figure("fig1", ["figures/fig1-1.png", "figures/fig1-2.png"], "Loss at ⟦m3⟧ steps.", at: "S1.F1"),
                          figure("fig2", ["figures/fig2-1.png"], "Old caption.", at: "S1.F2"),
                          figure("fig3", ["figures/fig3-1.svg"], "Drawn.", at: "S1.F3", svg: ["figures/fig3-1.svg": "<svg/>"])])
        XCTAssertEqual(mine.missingImages(in: dir), ["figures/fig1-1.png", "figures/fig1-2.png", "figures/fig2-1.png"])
        // The page now has another figure in front, numbers its formulas differently and changed the second caption.
        let page = paper([figure("fig1", ["figures/fig1-1.png"], "New one.", at: "S1.F0"),
                          figure("fig2", ["figures/fig2-1.png", "figures/fig2-2.png"], "Loss at ⟦m9⟧ steps.", at: "S1.F1"),
                          figure("fig3", ["figures/fig3-1.png"], "Another caption.", at: "S1.F2")])
        let downloads = ["fig1-1", "fig2-1", "fig2-2", "fig3-1"].map { LaTeXMLParser.ImageDownload(remoteURL: URL(string: "https://arxiv.org/html/x/\($0)-now.png")!, relativePath: "figures/\($0).png") }
        let plan = ArxivHTMLImporter.plan(for: ["figures/fig1-2.png", "figures/fig2-1.png"], of: mine, page: page, downloads: downloads)
        XCTAssertEqual(plan, [.init(remoteURL: URL(string: "https://arxiv.org/html/x/fig2-2-now.png")!, relativePath: "figures/fig1-2.png")])
    }
}
