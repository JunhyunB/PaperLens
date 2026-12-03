import SwiftUI
import WebKit
import PDFKit

/// ⌘F: one find bar for whatever is on screen. The store posts a request; the visible content
/// (reader web view, web page panes, PDF views) answers it and reports whether it found something.
struct FindRequest {
    enum Target: String { case reader, web, pdf }
    var query: String
    var backwards: Bool
    var target: Target
    var token: Int
}

extension Notification.Name {
    static let paperLensFind = Notification.Name("PaperLensFind")
}

@MainActor
enum Finder {
    /// Finds the next match in a web view (WebKit highlights it and scrolls to it).
    static func find(_ request: FindRequest, in webView: WKWebView?) {
        guard let webView, webView.window != nil else { return }
        guard !request.query.isEmpty else { webView.evaluateJavaScript("window.getSelection().removeAllRanges()"); return }
        let config = WKFindConfiguration()
        config.backwards = request.backwards
        config.wraps = true
        config.caseSensitive = false
        webView.find(request.query, configuration: config) { result in
            AppStore.shared.findReported(found: result.matchFound, token: request.token)
        }
    }
}

/// Keeps the matches of one PDF view so ⌘G steps through them.
@MainActor
final class PDFFindState {
    private var query = ""
    private var matches: [PDFSelection] = []
    private var position = 0
    private weak var document: PDFDocument?

    func find(_ request: FindRequest, in view: PDFView) -> Bool {
        guard let doc = view.document, !request.query.isEmpty else {
            view.highlightedSelections = nil
            view.clearSelection()
            query = ""; matches = []
            return false
        }
        if request.query != query || doc !== document {
            query = request.query
            document = doc
            matches = doc.findString(request.query, withOptions: [.caseInsensitive])
            matches.forEach { $0.color = NSColor.systemYellow.withAlphaComponent(0.45) }
            view.highlightedSelections = matches
            // Start at the first match on or after the page being read.
            let current = view.currentPage.map { doc.index(for: $0) } ?? 0
            position = matches.firstIndex { ($0.pages.first.map { doc.index(for: $0) } ?? 0) >= current } ?? 0
        } else if !matches.isEmpty {
            position = (position + (request.backwards ? matches.count - 1 : 1)) % matches.count
        }
        guard !matches.isEmpty else { return false }
        view.setCurrentSelection(matches[position], animate: true)
        view.go(to: matches[position])
        return true
    }
}

struct FindBar: View {
    @EnvironmentObject var store: AppStore
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("찾기", text: $store.findQuery)
                .textFieldStyle(.plain)
                .frame(width: 200)
                .focused($focused)
                .onSubmit { store.find(backwards: NSEvent.modifierFlags.contains(.shift)) }
            if let status = store.findStatus {
                Text(status).font(.callout).foregroundStyle(.secondary)
            }
            Button { store.find(backwards: true) } label: { Image(systemName: "chevron.up") }
                .help("이전 (⇧⌘G)")
            Button { store.find(backwards: false) } label: { Image(systemName: "chevron.down") }
                .help("다음 (⌘G)")
            Button { store.closeFind() } label: { Image(systemName: "xmark") }
                .help("닫기 (esc)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .padding(12)
        .onExitCommand { store.closeFind() }
        .onAppear { focused = true }
        .onChange(of: store.findFocusToken) { focused = true }
    }
}
