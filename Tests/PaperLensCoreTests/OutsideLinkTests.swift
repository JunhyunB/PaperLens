import XCTest
@testable import PaperLensCore

final class OutsideLinkTests: XCTestCase {
    func testOnlyWebAndMailAddressesAreOpened() {
        for link in ["https://arxiv.org/abs/1706.03762", "http://example.com/a?b=c#d", "HTTPS://EXAMPLE.COM/", "mailto:someone@example.com"] {
            XCTAssertTrue(OutsideLink.opens(URL(string: link)!), link)
        }
        // What a page's script can ask for as well: another app by its scheme, a local file, a script.
        for link in ["some-app://new?name=x", "file:///System/Applications/Calculator.app", "FILE:///etc/hosts",
                     "javascript:alert(1)", "data:text/html,x", "about:blank", "ftp://example.com/a.pdf", "tel:123", "/a/b", "a.html"] {
            XCTAssertFalse(OutsideLink.opens(URL(string: link)!), link)
        }
    }

    /// The view that reads a page for import turns down what it cannot load itself; WebKit would hand it to the system.
    func testAPageViewLoadsOnlyWhatItCanShow() {
        for link in ["https://example.com/a", "http://example.com/a", "file:///tmp/page.html", "about:blank", "about:srcdoc", "data:text/html,x", "blob:https://example.com/1"] {
            XCTAssertTrue(OutsideLink.loads(URL(string: link)!), link)
        }
        for link in ["some-app://new?name=x", "mailto:someone@example.com", "tel:123", "itms-apps://example.com/app", "x-apple.systempreferences:"] {
            XCTAssertFalse(OutsideLink.loads(URL(string: link)!), link)
        }
    }
}
