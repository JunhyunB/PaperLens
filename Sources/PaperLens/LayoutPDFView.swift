import SwiftUI
import PDFKit
import PaperLensCore

/// Layout-preserving papers: the translated PDF on the left, the original on the right. Hovering
/// a sentence on either side marks its counterpart; clicking also scrolls the other side to it.
struct LayoutPDFView: NSViewRepresentable {
    let originalURL: URL
    let translatedURL: URL
    let index: LayoutRenderIndex?
    let reloadToken: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSplitView {
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        let c = context.coordinator
        for view in [c.translated, c.original] {
            view.autoScales = true
            view.displayMode = .singlePageContinuous
            view.displayDirection = .vertical
            view.displayBox = .mediaBox
            view.backgroundColor = .windowBackgroundColor
            split.addArrangedSubview(view)
        }
        c.translated.onClick = { [weak c] page, point in c?.clicked(side: .translated, page: page, point: point) }
        c.original.onClick = { [weak c] page, point in c?.clicked(side: .original, page: page, point: point) }
        c.translated.onHover = { [weak c] page, point in c?.hovered(side: .translated, page: page, point: point) }
        c.original.onHover = { [weak c] page, point in c?.hovered(side: .original, page: page, point: point) }
        c.load(original: originalURL, translated: translatedURL, token: reloadToken, index: index)
        return split
    }

    func updateNSView(_ view: NSSplitView, context: Context) {
        context.coordinator.load(original: originalURL, translated: translatedURL, token: reloadToken, index: index)
    }

    enum Side { case translated, original }

    @MainActor
    final class Coordinator {
        let translated = SentencePDFView()
        let original = SentencePDFView()
        private var originalURL: URL?
        private var translatedURL: URL?
        private var token = -1
        private var index: LayoutRenderIndex?
        private var clickHighlights: [(PDFPage, PDFAnnotation)] = []
        private var hoverHighlights: [(PDFPage, PDFAnnotation)] = []
        private var hoverKey: String?
        private let findStates = (translated: PDFFindState(), original: PDFFindState())
        private var findObserver: NSObjectProtocol?

        init() {
            findObserver = NotificationCenter.default.addObserver(forName: .paperLensFind, object: nil, queue: .main) { [weak self] note in
                guard let request = note.userInfo?["request"] as? FindRequest, request.target == .pdf else { return }
                MainActor.assumeIsolated {
                    guard let self, self.translated.window != nil else { return }
                    let a = self.findStates.translated.find(request, in: self.translated)
                    let b = self.findStates.original.find(request, in: self.original)
                    AppStore.shared.findReported(found: a || b, token: request.token)
                }
            }
        }

        deinit { if let findObserver { NotificationCenter.default.removeObserver(findObserver) } }

        func load(original: URL, translated: URL, token: Int, index: LayoutRenderIndex?) {
            self.index = index
            if originalURL != original {
                originalURL = original
                self.original.document = PDFDocument(url: original)
            }
            if translatedURL != translated || self.token != token {
                translatedURL = translated
                self.token = token
                clear(&clickHighlights); clear(&hoverHighlights); hoverKey = nil
                // Keep the reading position across re-renders.
                let destination = self.translated.currentDestination
                let pageIndex = destination.flatMap { d in d.page.flatMap { self.translated.document?.index(for: $0) } }
                self.translated.document = PDFDocument(url: translated)
                if let destination, let pageIndex, let page = self.translated.document?.page(at: pageIndex) {
                    self.translated.go(to: PDFDestination(page: page, at: destination.point))
                }
            }
        }

        private func clear(_ list: inout [(PDFPage, PDFAnnotation)]) {
            for (page, a) in list { page.removeAnnotation(a) }
            list = []
        }

        // MARK: Hit testing

        private struct Hit {
            var sourceIDs: [String]
            var paragraphID: String
        }

        private func hit(side: Side, page: PDFPage, point: CGPoint) -> Hit? {
            guard let index else { return nil }
            switch side {
            case .translated:
                guard let doc = translated.document else { return nil }
                let pageIndex = doc.index(for: page)
                guard let target = index.target(at: point, page: pageIndex) else { return nil }
                return Hit(sourceIDs: index.sourceIDs(for: target), paragraphID: target.paragraphID)
            case .original:
                guard let doc = original.document else { return nil }
                let pageIndex = doc.index(for: page)
                guard let source = index.source(at: point, page: pageIndex) else { return nil }
                let targets = index.targets(forSourceID: source.id, paragraphID: source.paragraphID)
                var ids = Set(targets.flatMap(\.src))
                ids.insert(source.id)
                let ordered = index.sources.filter { $0.paragraphID == source.paragraphID && ids.contains($0.id) }.map(\.id)
                return Hit(sourceIDs: ordered.isEmpty ? [source.id] : ordered, paragraphID: source.paragraphID)
            }
        }

        private func rects(for hit: Hit) -> (source: [PageRect], target: [PageRect]) {
            guard let index else { return ([], []) }
            let ids = Set(hit.sourceIDs)
            let source = index.sources.filter { $0.paragraphID == hit.paragraphID && ids.contains($0.id) }.flatMap(\.rects)
            let siblings = index.targets.filter { $0.paragraphID == hit.paragraphID }
            var target = siblings.filter { !$0.src.isEmpty && !ids.isDisjoint(with: $0.src) }.flatMap(\.rects)
            if target.isEmpty { target = siblings.filter { $0.src.isEmpty }.flatMap(\.rects) }
            return (source, target)
        }

        // MARK: Interaction

        func hovered(side: Side, page: PDFPage, point: CGPoint) {
            guard let h = hit(side: side, page: page, point: point) else {
                if hoverKey != nil { clear(&hoverHighlights); hoverKey = nil }
                return
            }
            let key = h.paragraphID + ":" + h.sourceIDs.joined(separator: ",")
            guard key != hoverKey else { return }
            hoverKey = key
            clear(&hoverHighlights)
            let r = rects(for: h)
            paint(r.source, in: original, color: NSColor.systemYellow.withAlphaComponent(0.3), into: &hoverHighlights)
            paint(r.target, in: translated, color: NSColor.systemYellow.withAlphaComponent(0.3), into: &hoverHighlights)
        }

        func clicked(side: Side, page: PDFPage, point: CGPoint) {
            clear(&clickHighlights)
            guard let h = hit(side: side, page: page, point: point) else { return }
            let r = rects(for: h)
            paint(r.source, in: original, color: NSColor.systemYellow.withAlphaComponent(0.55), into: &clickHighlights)
            paint(r.target, in: translated, color: NSColor.systemYellow.withAlphaComponent(0.55), into: &clickHighlights)
            // Scroll the other side to the first rectangle.
            switch side {
            case .translated: scroll(original, to: r.source.first)
            case .original: scroll(translated, to: r.target.first)
            }
        }

        private func paint(_ rects: [PageRect], in view: PDFView, color: NSColor, into list: inout [(PDFPage, PDFAnnotation)]) {
            guard let doc = view.document else { return }
            for r in rects {
                guard let page = doc.page(at: r.page) else { continue }
                let annotation = PDFAnnotation(bounds: r.rect.insetBy(dx: -1, dy: -1), forType: .highlight, withProperties: nil)
                annotation.color = color
                page.addAnnotation(annotation)
                list.append((page, annotation))
            }
        }

        private func scroll(_ view: PDFView, to rect: PageRect?) {
            guard let rect, let page = view.document?.page(at: rect.page) else { return }
            let target = rect.rect
            let visibleHeight = view.bounds.height / max(view.scaleFactor, 0.01)
            let pageBounds = page.bounds(for: view.displayBox)
            var r = CGRect(x: target.midX, y: target.midY - visibleHeight / 2, width: 1, height: visibleHeight)
            r.origin.y = min(max(r.origin.y, pageBounds.minY), max(pageBounds.minY, pageBounds.maxY - visibleHeight))
            view.go(to: r, on: page)
        }
    }
}

/// PDFView that reports clicks and hovers in page coordinates.
final class SentencePDFView: PDFView {
    var onClick: ((PDFPage, CGPoint) -> Void)?
    var onHover: ((PDFPage, CGPoint) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        report(event, handler: onClick)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        report(event, handler: onHover)
    }

    private func report(_ event: NSEvent, handler: ((PDFPage, CGPoint) -> Void)?) {
        guard let handler else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard let page = page(for: local, nearest: false) else { return }
        handler(page, convert(local, to: page))
    }
}
