import XCTest
@testable import PaperLensCore

final class SentenceSplitterTests: XCTestCase {
    let splitter = SentenceSplitter()

    func testBasicSplit() {
        let s = splitter.split("We propose a method. It works well. Results follow.")
        XCTAssertEqual(s, ["We propose a method.", "It works well.", "Results follow."])
    }

    func testEtAlDoesNotSplit() {
        let s = splitter.split("This follows Vaswani et al. (2017) closely. We extend it.")
        XCTAssertEqual(s.count, 2)
        XCTAssertTrue(s[0].hasPrefix("This follows"))
    }

    func testAbbreviationsDoNotSplit() {
        let s = splitter.split("See Fig. 3 for details, e.g. the top row. Sec. 4 discusses it.")
        XCTAssertEqual(s.count, 2)
    }

    func testPlaceholdersSurvive() {
        let text = "Let ⟦m1⟧ be the input. Then ⟦m2⟧ follows."
        let s = splitter.split(text)
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(MathPlaceholder.ids(in: s[0]), ["m1"])
        XCTAssertEqual(MathPlaceholder.ids(in: s[1]), ["m2"])
    }

    func testLowercaseContinuationMerges() {
        XCTAssertTrue(splitter.shouldMerge(previous: "This is approx.", next: "half of it."))
        XCTAssertFalse(splitter.shouldMerge(previous: "This is the end.", next: "Next sentence."))
    }

    func testWhitespaceNormalization() {
        let s = splitter.split("Line one\n   continues here .  Second\u{00A0}sentence ( inside ) ends.")
        XCTAssertEqual(s, ["Line one continues here.", "Second sentence (inside) ends."])
    }
}

final class ArxivIDTests: XCTestCase {
    func testParsing() {
        XCTAssertEqual(ArxivID(parsing: "2404.16130")?.description, "2404.16130")
        XCTAssertEqual(ArxivID(parsing: "2404.16130v2")?.version, 2)
        XCTAssertEqual(ArxivID(parsing: "https://arxiv.org/abs/2404.16130v1")?.description, "2404.16130v1")
        XCTAssertEqual(ArxivID(parsing: "https://arxiv.org/pdf/2410.05229")?.base, "2410.05229")
        XCTAssertEqual(ArxivID(parsing: "arxiv.org/html/2410.05229v3/")?.description, "2410.05229v3")
        XCTAssertEqual(ArxivID(parsing: "hep-th/9901001")?.base, "hep-th/9901001")
        XCTAssertNil(ArxivID(parsing: "not an id"))
    }
}
