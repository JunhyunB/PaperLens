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
        context.coordinator.jump(to: jump.text, in: view)
    }

    final class Coordinator {
        var loadedURL: URL?
        var lastToken = 0

        func load(_ url: URL, into view: PDFView) {
            guard loadedURL != url else { return }
            loadedURL = url
            view.document = PDFDocument(url: url)
        }

        func jump(to text: String, in view: PDFView) {
            guard let document = view.document else { return }
            var query = text
            while !query.isEmpty {
                let hits = document.findString(query, withOptions: [.caseInsensitive, .diacriticInsensitive])
                if let first = hits.first {
                    view.go(to: first)
                    view.setCurrentSelection(first, animate: true)
                    return
                }
                // Shorten from the end: PDF text often breaks on hyphenation and ligatures.
                let words = query.split(separator: " ")
                guard words.count > 2 else { return }
                query = words.dropLast().joined(separator: " ")
            }
        }
    }
}
