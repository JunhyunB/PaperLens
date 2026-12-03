import SwiftUI
import WebKit
import PaperLensCore

/// Shows the ORIGINAL web page and swaps its text for the translation in place (Reader/webpage.js),
/// so the page keeps its layout, styles and interactions. New paragraphs are pushed as they arrive.
struct WebPageView: NSViewRepresentable {
    let entryID: String
    let url: URL
    let document: PaperDocument?
    let index: WebPageIndex
    /// true = show the page as it was (translation taken out).
    let original: Bool
    let revision: Int
    /// Bumped after "페이지 다시 읽기": the page itself is loaded again.
    var reloadToken = 0
    /// `.source` = right pane of the side-by-side view: the original text, wrapped sentence by sentence.
    var role: Role = .translated
    /// Side-by-side: both panes share one link and report hover/scroll through it.
    var link: WebPaneLink? = nil
    var linked = false

    enum Role { case translated, source }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.add(WeakMessageHandler(context.coordinator), name: "paperlens")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = true
        context.coordinator.webView = view
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        c.document = document
        c.index = index
        c.original = original
        c.role = role
        c.linked = linked
        if c.link !== link {
            c.link?.detach(c)
            c.link = link
        }
        link?.attach(c, role: role)
        if c.entryID != entryID || c.reloadToken != reloadToken {
            c.entryID = entryID
            c.reloadToken = reloadToken
            c.pageURL = url
            c.reset()
            view.load(URLRequest(url: url))
        } else {
            c.sync()
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var entryID: String?
        var pageURL: URL?
        var document: PaperDocument?
        var index: WebPageIndex?
        var original = false
        var role: Role = .translated
        var linked = false
        var reloadToken = 0
        weak var link: WebPaneLink?
        private var appliedLinked = false
        private var sentSources = false
        private var ready = false
        private var sent: [String: Date] = [:]
        private var appliedOriginal = false
        private var generation = 0
        private var findObserver: NSObjectProtocol?

        override init() {
            super.init()
            findObserver = NotificationCenter.default.addObserver(forName: .paperLensFind, object: nil, queue: .main) { [weak self] note in
                guard let request = note.userInfo?["request"] as? FindRequest, request.target == .web else { return }
                MainActor.assumeIsolated { Finder.find(request, in: self?.webView) }
            }
        }

        deinit { if let findObserver { NotificationCenter.default.removeObserver(findObserver) } }

        func reset() {
            ready = false
            sent = [:]
            sentSources = false
            appliedLinked = false
            appliedOriginal = false
            generation += 1
        }

        /// Pushes paragraphs translated since the last push, and the current mode.
        func sync() {
            guard ready, let webView, let document, let index else { return }
            if appliedLinked != linked {
                appliedLinked = linked
                webView.evaluateJavaScript(WebPageScript.setLinked(linked))
            }
            if role == .source {
                // The original pane gets every unit once, as its own source sentences.
                if !sentSources {
                    sentSources = true
                    webView.evaluateJavaScript(WebPageScript.setTranslations(index.sourcesJSON(document: document)))
                }
                return
            }
            var fresh = Set<String>()
            for unit in index.units {
                guard let t = document.translation.paragraphs[unit.id], t.status == .done else { continue }
                if sent[unit.id] != t.updatedAt { fresh.insert(unit.id); sent[unit.id] = t.updatedAt }
            }
            if !fresh.isEmpty {
                webView.evaluateJavaScript(WebPageScript.setTranslations(index.translationsJSON(document: document, only: fresh)))
            }
            if appliedOriginal != original {
                appliedOriginal = original
                webView.evaluateJavaScript(WebPageScript.setMode(original ? "original" : "translation"))
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            reset()
            let current = generation
            // Give the page's own scripts a moment to build the DOM before reading it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, self.generation == current, let source = try? WebPageScript.source() else { return }
                webView.evaluateJavaScript(source + "\n;true") { [weak self] _, _ in
                    guard let self, self.generation == current else { return }
                    self.ready = true
                    self.sync()
                }
            }
        }

        /// hover / leave / click / scroll from the page script: pass it to the other pane.
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard linked, JSONSerialization.isValidJSONObject(message.body),
                  let data = try? JSONSerialization.data(withJSONObject: message.body) else { return }
            link?.forward(from: self, json: String(decoding: data, as: UTF8.self))
        }

        func receive(_ json: String) {
            guard ready else { return }
            webView?.evaluateJavaScript(WebPageScript.receive(json))
        }

        /// Links that leave the page open in the default browser; the reader stays on the paper.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard action.navigationType == .linkActivated, let target = action.request.url, let pageURL else {
                decisionHandler(.allow); return
            }
            func bare(_ u: URL) -> String {
                var c = URLComponents(url: u, resolvingAgainstBaseURL: true)
                c?.fragment = nil
                return c?.string ?? u.absoluteString
            }
            if bare(target) == bare(pageURL) || bare(target) == bare(webView.url ?? pageURL) {
                decisionHandler(.allow)
            } else {
                NSWorkspace.shared.open(target)
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let target = action.request.url { NSWorkspace.shared.open(target) }
            return nil
        }
    }
}


/// Connects the two panes of the side-by-side web view: whatever one page reports goes to the other.
@MainActor
final class WebPaneLink: ObservableObject {
    private weak var translated: WebPageView.Coordinator?
    private weak var source: WebPageView.Coordinator?

    func attach(_ c: WebPageView.Coordinator, role: WebPageView.Role) {
        if role == .translated { translated = c } else { source = c }
        if !probed, translated != nil, source != nil, ProcessInfo.processInfo.environment["PAPERLENS_PROBE"] == "1" {
            probed = true
            probe()
        }
    }

    private var probed = false

    /// PAPERLENS_PROBE=1 (reproductions): scroll the translated pane by script and log where both panes are,
    /// to check the real message path page -> app -> other page without anyone at the mouse.
    private func probe() {
        func anchors(_ label: String) {
            for (name, c) in [("translated", translated), ("source", source)] {
                c?.webView?.evaluateJavaScript("JSON.stringify({a: window.__paperlens && window.__paperlens.anchor(), y: Math.round(window.scrollY), hl: document.querySelectorAll('.pl-hl2').length})") { value, _ in
                    NSLog("PaperLens probe %@ %@: %@", label, name, (value as? String) ?? "nil")
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            self?.translated?.webView?.evaluateJavaScript("window.scrollTo({top: 6000, behavior: 'instant'}); true")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                anchors("after-scroll")
                // A real hover is a mouse event; send the same event the page listens for.
                self?.translated?.webView?.evaluateJavaScript("(function(){var s=[...document.querySelectorAll('article p[data-pl-id] .pl-s')].find(x=>{var r=x.getBoundingClientRect();return r.top>150&&r.top<innerHeight-80&&x.textContent.length>30});if(s)s.dispatchEvent(new MouseEvent('mouseover',{bubbles:true}));return !!s})()")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { anchors("after-hover") }
            }
        }
    }

    func detach(_ c: WebPageView.Coordinator) {
        if translated === c { translated = nil }
        if source === c { source = nil }
    }

    func forward(from c: WebPageView.Coordinator, json: String) {
        (c === translated ? source : translated)?.receive(json)
    }
}

/// WKUserContentController keeps its handlers alive; this keeps it from retaining the coordinator.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// A web page paper: the translated page alone, or (대조) with the original page beside it.
struct WebPaperView: View {
    @EnvironmentObject var store: AppStore
    let entryID: String
    let url: URL
    let index: WebPageIndex
    @StateObject private var link = WebPaneLink()

    var body: some View {
        let compare = store.readerMode == .compare
        HSplitView {
            WebPageView(entryID: entryID, url: url, document: store.document(for: entryID), index: index,
                        original: store.readerMode == .original, revision: store.webRevision, reloadToken: store.webReloadToken,
                        role: .translated, link: link, linked: compare)
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            if compare {
                WebPageView(entryID: entryID, url: url, document: store.document(for: entryID), index: index,
                            original: false, revision: store.webRevision, reloadToken: store.webReloadToken,
                            role: .source, link: link, linked: true)
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.move(edge: .trailing))
            }
        }
    }
}
