import SwiftUI
import PDFKit
import PaperLensCore

/// Original PDF beside the translation. Jumps to a paragraph when the reader reports a click.
struct PDFPanel: NSViewRepresentable {
    let url: URL
    let jump: AppStore.PDFJump?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .windowBackgroundColor
        context.coordinator.load(url, into: view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        context.coordinator.load(url, into: view)
        guard let jump, jump.token != context.coordinator.lastToken else { return }
        context.coordinator.lastToken = jump.token
        context.coordinator.jump(to: jump.texts, pageHint: jump.pageHint, in: view)
    }

    final class Coordinator {
        var loadedURL: URL?
        var lastToken = 0

        func load(_ url: URL, into view: PDFView) {
            guard loadedURL != url else { return }
            loadedURL = url
            pageTextCache = [:]
            highlights = []
            view.document = PDFDocument(url: url)
        }

        private var highlights: [(PDFPage, PDFAnnotation)] = []

        func clearHighlights() {
            for (page, annotation) in highlights { page.removeAnnotation(annotation) }
            highlights = []
        }

        private var pageTextCache: [Int: NormalizedText] = [:]

        private func normalizedText(of document: PDFDocument, page index: Int) -> NormalizedText? {
            if let cached = pageTextCache[index] { return cached }
            guard let page = document.page(at: index), let text = page.string else { return nil }
            let n = NormalizedText(text)
            pageTextCache[index] = n
            return n
        }

        /// Finds each sentence, paints it with a yellow highlight annotation, and centers the first hit.
        func jump(to texts: [String], pageHint: Int?, in view: PDFView) {
            guard let document = view.document else { return }
            clearHighlights()
            var found: [PDFSelection] = []
            var lastPage = pageHint
            for text in texts {
                if let (sel, page) = find(text, in: document, near: lastPage) {
                    found.append(sel)
                    lastPage = page
                }
            }
            guard let first = found.first else { return }

            for sel in found {
                for line in sel.selectionsByLine() {
                    for page in line.pages {
                        let bounds = line.bounds(for: page).insetBy(dx: -1, dy: -1)
                        let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                        annotation.color = NSColor.systemYellow.withAlphaComponent(0.55)
                        page.addAnnotation(annotation)
                        highlights.append((page, annotation))
                    }
                }
            }

            guard let page = first.pages.first else { return }
            let target = first.bounds(for: page)
            let visibleHeight = view.bounds.height / max(view.scaleFactor, 0.01)
            let pageBounds = page.bounds(for: view.displayBox)
            var rect = CGRect(x: target.midX, y: target.midY - visibleHeight / 2, width: 1, height: visibleHeight)
            rect.origin.y = min(max(rect.origin.y, pageBounds.minY), max(pageBounds.minY, pageBounds.maxY - visibleHeight))
            view.go(to: rect, on: page)
        }

        /// Normalized substring search (hyphenation, ligatures, quotes, whitespace) page by page.
        /// The hinted page and its neighbours are searched first, then the rest; longer queries win.
        private func find(_ text: String, in document: PDFDocument, near hint: Int?) -> (PDFSelection, Int)? {
            let count = document.pageCount
            guard count > 0 else { return nil }
            var order: [Int] = []
            if let hint {
                for i in [hint, hint + 1, hint - 1] where i >= 0 && i < count { order.append(i) }
            }
            for i in 0..<count where !order.contains(i) { order.append(i) }

            for query in PDFTextLocator.attempts(for: text) {
                for index in order {
                    guard let normalized = normalizedText(of: document, page: index),
                          let range = normalized.find(query),
                          let page = document.page(at: index),
                          let selection = page.selection(for: range) else { continue }
                    return (selection, index)
                }
            }
            return nil
        }
    }
}
