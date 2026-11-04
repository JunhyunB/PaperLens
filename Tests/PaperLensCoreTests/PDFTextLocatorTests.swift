import XCTest
@testable import PaperLensCore

final class PDFTextLocatorTests: XCTestCase {
    func testFindsAcrossHyphenatedLineBreakAndLigature() {
        let page = "Mechanistic interpretability of Transformer mod-\nels commonly relies on training auxiliary proxy\nmodels, such as Sparse Autoencoders. The \u{FB01}rst step is simple."
        let n = NormalizedText(page)
        let query = "interpretability of Transformer models commonly relies on training auxiliary proxy models"
        let range = n.find(query)
        XCTAssertNotNil(range)
        let found = (page as NSString).substring(with: range!)
        XCTAssertTrue(found.hasPrefix("interpretability of Transformer mod-"))
        XCTAssertTrue(found.hasSuffix("proxy\nmodels"))

        let lig = n.find("The first step")
        XCTAssertNotNil(lig)
        XCTAssertEqual((page as NSString).substring(with: lig!), "The \u{FB01}rst step")
    }

    func testQuotesHyphensAndCaseAreIgnored() {
        let page = "We call this “position-wise” scaling – it works."
        let n = NormalizedText(page)
        XCTAssertNotNil(n.find("we call this \"positionwise\" scaling"))
        XCTAssertNotNil(n.find("\"position-wise\" scaling - it works"))
        XCTAssertNil(n.find("something absent"))
    }

    func testAttemptsShrink() {
        let a = PDFTextLocator.attempts(for: "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen")
        XCTAssertEqual(a.first?.split(separator: " ").count, 16)
        XCTAssertTrue(a.contains { $0.split(separator: " ").count == 14 })
        XCTAssertTrue(a.contains { $0.split(separator: " ").count == 4 })
    }
}
