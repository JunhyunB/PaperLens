import SwiftUI
import PDFKit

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
        context.coordinator.jump(to: jump.texts, in: view)
    }

    final class Coordinator {
        var loadedURL: URL?
        var lastToken = 0

        func load(_ url: URL, into view: PDFView) {
            guard loadedURL != url else { return }
            loadedURL = url
            view.document = PDFDocument(url: url)
        }

        private var highlights: [(PDFPage, PDFAnnotation)] = []

        func clearHighlights() {
            for (page, annotation) in highlights { page.removeAnnotation(annotation) }
            highlights = []
        }

        /// Finds each sentence, paints it with a yellow highlight annotation, and centers the first hit.
        func jump(to texts: [String], in view: PDFView) {
            guard let document = view.document else { return }
            clearHighlights()
            var found: [PDFSelection] = []
            for text in texts {
                if let sel = find(text, in: document) { found.append(sel) }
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

        /// Tries the whole sentence, then shorter word windows (PDF text breaks on hyphenation and ligatures).
        private func find(_ text: String, in document: PDFDocument) -> PDFSelection? {
            let cleaned = text
                .replacingOccurrences(of: "[“”]", with: "\"", options: .regularExpression)
                .replacingOccurrences(of: "[‘’]", with: "'", options: .regularExpression)
            let words = cleaned.split(separator: " ").map(String.init)
            var attempts: [String] = [cleaned]
            for n in [14, 10, 7, 5, 4] where words.count > n { attempts.append(words.prefix(n).joined(separator: " ")) }
            if words.count > 8 { attempts.append(words.dropFirst(words.count / 2).prefix(6).joined(separator: " ")) }
            for query in attempts where query.count >= 12 || query == cleaned {
                if let hit = document.findString(query, withOptions: [.caseInsensitive, .diacriticInsensitive]).first {
                    return hit
                }
            }
            return nil
        }
    }
}
