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
    /// Blocks of the original, for finding its figures.
    var model: LayoutModel? = nil
    var marks: [PaperNotes.Mark] = []
    var jump: LayoutJump?
    /// Paragraph id of the title: no place to stop reading at.
    var title = ""
    var bookmark: BookmarkLine?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSplitView {
        let split = EqualSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        let c = context.coordinator
        for view in [c.translated, c.original] {
            view.autoScales = true
            view.displayMode = .singlePageContinuous
            view.displayDirection = .vertical
            view.displayBox = .mediaBox
            view.backgroundColor = PL.sheetNS
            split.addArrangedSubview(view)
        }
        split.arrangesAllSubviews = false
        split.addSubview(split.edge)
        c.translated.onClick = { [weak c] page, point in c?.clicked(side: .translated, page: page, point: point) }
        c.original.onClick = { [weak c] page, point in c?.clicked(side: .original, page: page, point: point) }
        c.translated.onHover = { [weak c] page, point in c?.hovered(side: .translated, page: page, point: point) }
        c.original.onHover = { [weak c] page, point in c?.hovered(side: .original, page: page, point: point) }
        c.translated.pencil.words = { [weak c] in c?.draggedWords() }
        for view in [c.translated, c.original] { view.pencil.changedLines = { [weak c] on in if on { c?.settle() } } }
        c.translated.onSelection = { [weak c] selection, from, to in c?.selected(side: .translated, selection: selection, from: from, to: to) }
        c.original.onSelection = { [weak c] selection, from, to in c?.selected(side: .original, selection: selection, from: from, to: to) }
        for view in [c.translated, c.original] {
            view.onTap = { [weak c] page, point in c?.tapped(page, point) }
            view.isGap = { [weak c] page, point in c?.gap(page, point) != nil }
            view.isPicture = { [weak c] page, point in c?.picture(page, point) != nil }
        }
        c.load(original: originalURL, translated: translatedURL, token: reloadToken, index: index)
        c.findPictures(model)
        c.findEnds(model, title: title)
        c.setMarks(marks)
        c.setBookmark(bookmark, waiting: jump)
        c.jump(jump)
        return split
    }

    func updateNSView(_ view: NSSplitView, context: Context) {
        context.coordinator.load(original: originalURL, translated: translatedURL, token: reloadToken, index: index)
        context.coordinator.findPictures(model)
        context.coordinator.findEnds(model, title: title)
        context.coordinator.setMarks(marks)
        context.coordinator.setBookmark(bookmark, waiting: jump)
        context.coordinator.jump(jump)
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
        private var markHighlights: [(PDFPage, PDFAnnotation)] = []
        /// Where a click opens a memo ("memo:<id>") or a question.
        private var markAreas: [(side: Side, place: PageRect, token: String)] = []
        private var words: PDFWords?
        private var marks: [PaperNotes.Mark] = []
        private var marksPainted = false
        private var jumpToken = 0
        /// The place jumped to, while it is still the marked one: marked again when the PDF is written anew.
        private var shown: LayoutJump?
        /// The memo or question opened last, until the next click: another click on the same words opens the next one.
        private var opened: String?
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
            bookmarkObserver = NotificationCenter.default.addObserver(forName: .paperLensBookmark, object: nil, queue: .main) { [weak self] note in
                guard let request = note.userInfo?["request"] as? BookmarkRequest else { return }
                MainActor.assumeIsolated {
                    guard let self, self.translated.window != nil else { return }
                    if request == .here { self.bookmarkHere() } else { self.showBookmark() }
                }
            }
        }

        deinit { [findObserver, bookmarkObserver].compactMap { $0 }.forEach(NotificationCenter.default.removeObserver) }

        func load(original: URL, translated: URL, token: Int, index: LayoutRenderIndex?) {
            if self.index != index { marksPainted = false }
            self.index = index
            if originalURL != original {
                originalURL = original
                shown = nil
                self.original.document = PDFDocument(url: original)
                words = self.original.document.map(PDFWords.init)
                marksPainted = false
                bookmarkPainted = false
                opening = true
            }
            if translatedURL != translated || self.token != token {
                translatedURL = translated
                self.token = token
                clear(&clickHighlights); clear(&hoverHighlights); hoverKey = nil
                marksPainted = false
                bookmarkPainted = false
                self.translated.hideBar()
                // Keep the reading position across re-renders.
                let destination = self.translated.currentDestination
                let pageIndex = destination.flatMap { d in d.page.flatMap { self.translated.document?.index(for: $0) } }
                self.translated.document = PDFDocument(url: translated)
                if let destination, let pageIndex, let page = self.translated.document?.page(at: pageIndex) {
                    self.translated.go(to: PDFDestination(page: page, at: destination.point))
                }
                if let shown { mark(shown) }
            }
        }

        private func clear(_ list: inout [(PDFPage, PDFAnnotation)]) {
            for (page, a) in list { page.removeAnnotation(a) }
            list = []
        }

        // MARK: Figures

        private var pictures: LayoutPictures?
        private var picturesOf: URL?

        /// Looks for the figures in the background: a long paper takes a second or two.
        func findPictures(_ model: LayoutModel?) {
            guard let url = originalURL, picturesOf != url, let model else { return }
            picturesOf = url
            pictures = nil
            Task { [weak self] in
                let found = await Task.detached(priority: .utility) { PDFDocument(url: url).map { LayoutFigures.find(in: model, pdf: $0) } ?? [] }.value
                guard let self, self.originalURL == url, !found.isEmpty, let folder = try? AppStore.shared.pictureFolder() else { return }
                self.pictures = LayoutPictures(figures: found, pdf: url, directory: folder)
            }
        }

        /// The figure at a place on either PDF: both have it at the same spot. Translated text wins.
        func picture(_ page: PDFPage, _ point: CGPoint) -> LayoutFigure? {
            guard gap(page, point) == nil, let pictures, let index = page.document?.index(for: page) else { return nil }
            let side: Side = page.document === translated.document ? .translated : .original
            return hit(side: side, page: page, point: point) == nil ? pictures.figure(at: point, page: index) : nil
        }

        func openPicture(_ page: PDFPage, _ point: CGPoint) {
            let store = AppStore.shared
            guard let pictures, let f = picture(page, point), let id = store.selectedID, let doc = store.document(for: id) else { return }
            let views = [translated, original]
            views.forEach { $0.resting = true }
            store.showPictures(doc.pictures(of: pictures.figures), in: pictures.directory, from: pictures, at: FigurePick(figure: f.id, path: f.path)) {
                views.forEach { $0.resting = false }
            }
        }

        // MARK: Bookmark ("여기까지 읽음")

        private var ends: LayoutEnds?
        private var endsOf: URL?
        private var bookmark: BookmarkLine?
        private var bookmarkPainted = false
        private var bookmarkMarks: [(PDFPage, PDFAnnotation)] = []
        private var ghost: [(PDFPage, PDFAnnotation)] = []
        private var ghostID: String?
        private var ghostTimer: DispatchWorkItem?
        /// The PDF was just opened: it goes to the bookmark.
        private var opening = false
        private var bookmarkObserver: NSObjectProtocol?

        func findEnds(_ model: LayoutModel?, title: String) {
            guard let url = originalURL, endsOf != url, let model else { return }
            endsOf = url
            ends = LayoutEnds(model, title: title)
            bookmarkPainted = false
        }

        /// The line, and what was read before it a little fainter, on both PDFs.
        func setBookmark(_ new: BookmarkLine?, waiting jump: LayoutJump?) {
            guard new != bookmark || !bookmarkPainted, ends != nil else { return }
            bookmark = new
            bookmarkPainted = true
            clear(&bookmarkMarks)
            hideGhost()
            guard let new, let end = ends?.end(of: new.id) else { opening = false; return }
            for view in [translated, original] {
                guard let doc = view.document, let page = doc.page(at: end.page) else { continue }
                for i in 0..<end.page { if let p = doc.page(at: i) { let b = p.bounds(for: .mediaBox); add(ReadVeil([b], page: b), to: p, &bookmarkMarks) } }
                add(ReadVeil(ends?.readBlocks(of: new.id) ?? [], page: page.bounds(for: .mediaBox)), to: page, &bookmarkMarks)
                add(ReadingLine(end, when: new.when), to: page, &bookmarkMarks)
            }
            guard opening else { return }
            opening = false
            guard !new.finished, jump == nil || jump?.token == jumpToken else { return }
            // The views have no size yet.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in if self?.bookmark == new { self?.showBookmark() } }
        }

        private func add(_ a: PDFAnnotation, to page: PDFPage, _ list: inout [(PDFPage, PDFAnnotation)]) {
            page.addAnnotation(a)
            list.append((page, a))
        }

        func showBookmark() {
            guard let end = bookmark.flatMap({ ends?.end(of: $0.id) }) else { return }
            let place = PageRect(page: end.page, rect: CGRect(x: end.left, y: end.y, width: end.right - end.left, height: 1))
            scroll(translated, to: place)
            scroll(original, to: place)
        }

        /// The space between paragraphs at a point: both PDFs have it at the same spot.
        func gap(_ page: PDFPage, _ point: CGPoint) -> LayoutEnds.End? {
            guard let index = page.document?.index(for: page) else { return nil }
            return ends?.end(at: point, page: index)
        }

        func tapped(_ page: PDFPage, _ point: CGPoint) {
            if let end = gap(page, point) { choose(end) } else { openPicture(page, point) }
        }

        private func choose(_ end: LayoutEnds.End) {
            hideGhost()
            AppStore.shared.setBookmark(end.paragraphID == bookmark?.id ? nil : end.paragraphID)
        }

        /// The paragraph under the pointer; without a pointer on a page, the one at the middle of the window.
        private func bookmarkHere() {
            var place: (PDFPage, CGPoint)?
            for view in [translated, original] {
                guard let mouse = view.window?.mouseLocationOutsideOfEventStream else { continue }
                let local = view.convert(mouse, from: nil)
                if view.bounds.contains(local), let page = view.page(for: local, nearest: false) { place = (page, view.convert(local, to: page)) }
            }
            if place == nil {
                let local = NSPoint(x: translated.bounds.width * 0.3, y: translated.bounds.height * (translated.isFlipped ? 0.45 : 0.55))
                if let page = translated.page(for: local, nearest: true) { place = (page, translated.convert(local, to: page)) }
            }
            guard let (page, point) = place, let index = page.document?.index(for: page) else { return }
            let side: Side = page.document === translated.document ? .translated : .original
            let under = hit(side: side, page: page, point: point).flatMap { ends?.end(of: $0.paragraphID) }
            if let end = under ?? ends?.nearest(to: point, page: index) { choose(end) }
        }

        private func showGhost(_ end: LayoutEnds.End) {
            guard ghostID != end.paragraphID else { return }
            hideGhost()
            guard end.paragraphID != bookmark?.id else { return }
            ghostID = end.paragraphID
            // Not while the pointer only passes.
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                for view in [self.translated, self.original] {
                    if let page = view.document?.page(at: end.page) { self.add(ReadingLine(end, when: nil), to: page, &self.ghost) }
                }
            }
            ghostTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.11, execute: work)
        }

        private func hideGhost() {
            ghostTimer?.cancel()
            ghostTimer = nil
            ghostID = nil
            clear(&ghost)
        }

        // MARK: Memos and questions

        /// Colours the words a memo (apricot) or a question (lavender) was made on, on the side they were selected on.
        func setMarks(_ new: [PaperNotes.Mark]) {
            guard new != marks || !marksPainted else { return }
            marks = new
            marksPainted = true
            clear(&markHighlights)
            markAreas = []
            let found = marks.map { (mark: $0, places: places(of: $0)) }
            for f in found {
                markAreas += f.places.target.map { (.translated, $0, f.mark.token) } + f.places.source.map { (.original, $0, f.mark.token) }
            }
            // Two memos on the same words: one coat of colour is enough.
            var coated: [Side: Set<PageRect>] = [:]
            for (m, places) in found {
                for (side, rects) in [(Side.translated, places.target), (.original, places.source)] {
                    let bare = rects.filter { m.kind == .ask || coated[side, default: []].insert($0).inserted }
                    if places.lost { paint(bare, in: view(side), .lost, into: &markHighlights) }
                    else { highlight(bare, of: m, on: side, m.kind == .memo ? .memo : .ask, into: &markHighlights) }
                }
            }
            if let shown { mark(shown) }
        }

        private func view(_ side: Side) -> SentencePDFView { side == .translated ? translated : original }

        /// Highlighter over the words of a mark: only the upper or lower half where one of the other kind is on them, too.
        private func highlight(_ rects: [PageRect], of m: PaperNotes.Mark, on side: Side, _ look: WordMark.Look, into list: inout [(PDFPage, PDFAnnotation)]) {
            guard let doc = view(side).document else { return }
            let other = m.kind == .memo ? "ask:" : "memo:"
            let shared = markAreas.filter { $0.side == side && $0.token.hasPrefix(other) }.map(\.place)
            for band in MarkBand.cut(rects, shared: shared, part: m.kind == .memo ? .upper : .lower) {
                guard let page = doc.page(at: band.page) else { continue }
                let annotation = WordMark(band, look)
                page.addAnnotation(annotation)
                list.append((page, annotation))
            }
        }

        /// The words of a memo or a question; its sentences when it was made without a selection, or (`lost`) when
        /// its words are not there any more.
        private func places(of m: PaperNotes.Mark) -> (source: [PageRect], target: [PageRect], lost: Bool) {
            guard let index else { return ([], [], false) }
            var source: [PageRect] = [], target: [PageRect] = []
            for piece in m.pieces {
                let here = piece.side == .src ? [] : index.places(of: piece)
                target += here
                if piece.side == .src || (piece.side == nil && here.isEmpty) { source += words?.places(of: piece, in: index) ?? [] }
            }
            if !source.isEmpty || !target.isEmpty { return (source, target, false) }
            let whole = rects(for: Hit(sourceIDs: sentenceIDs(of: m), paragraphID: m.paragraphID))
            // Until the translated PDF is written again its words are not known: nothing is lost yet.
            return (whole.source, whole.target, !m.pieces.isEmpty && index.knowsWords)
        }

        private func sentenceIDs(of mark: PaperNotes.Mark) -> [String] {
            if !mark.sentenceIDs.isEmpty { return mark.sentenceIDs }
            return index?.sources.filter { $0.paragraphID == mark.paragraphID }.map(\.id) ?? []
        }

        /// Scrolls both PDFs to a memo's words, or to sentences that were searched for, and marks them until the next click.
        func jump(_ jump: LayoutJump?) {
            guard let jump, jump.token != jumpToken else { return }
            jumpToken = jump.token
            shown = jump
            opened = jump.note
            let r = mark(jump)
            scroll(original, to: r.source.first)
            scroll(translated, to: r.target.first)
        }

        /// Answers where both PDFs show that place.
        @discardableResult
        private func mark(_ jump: LayoutJump) -> (source: [PageRect], target: [PageRect]) {
            var ids = jump.sentenceIDs
            if ids.isEmpty { ids = index?.sources.filter { $0.paragraphID == jump.paragraphID }.map(\.id) ?? [] }
            let sentences = rects(for: Hit(sourceIDs: ids, paragraphID: jump.paragraphID))
            clear(&clickHighlights)
            guard let note = jump.note, let m = marks.first(where: { $0.token == note }) else {
                paint(sentences.source, in: original, .chosen, into: &clickHighlights)
                paint(sentences.target, in: translated, .chosen, into: &clickHighlights)
                return sentences
            }
            let own = places(of: m), look: WordMark.Look = m.kind == .memo ? .memoOpen : .askOpen
            highlight(own.source, of: m, on: .original, look, into: &clickHighlights)
            highlight(own.target, of: m, on: .translated, look, into: &clickHighlights)
            return (own.source.isEmpty ? sentences.source : own.source, own.target.isEmpty ? sentences.target : own.target)
        }

        /// The words of the translation under the drag that is going on.
        func draggedWords() -> [(page: PDFPage, rect: CGRect)]? {
            guard let index, index.knowsWords, let doc = translated.document, let drag = translated.drag else { return nil }
            func place(_ p: NSPoint) -> (page: Int, point: CGPoint)? {
                translated.page(for: p, nearest: true).map { (doc.index(for: $0), translated.convert(p, to: $0)) }
            }
            guard let a = place(drag.from), let b = place(drag.to) else { return nil }
            return index.selection(from: a, to: b).pieces.flatMap(index.places(of:)).compactMap { r in doc.page(at: r.page).map { ($0, r.rect) } }
        }

        /// While words are being selected the sentences under the pointer have no ground.
        func settle() {
            clear(&hoverHighlights); hoverKey = nil
            clear(&clickHighlights); shown = nil
        }

        /// Text was selected by dragging: find its words and offer "memo / question" next to the pointer.
        func selected(side: Side, selection: PDFSelection, from: NSPoint, to: NSPoint) {
            guard let index else { return }
            let view = side == .translated ? translated : original
            func place(_ p: NSPoint) -> (page: Int, point: CGPoint)? {
                guard let page = view.page(for: p, nearest: true), let n = view.document?.index(for: page) else { return nil }
                return (n, view.convert(p, to: page))
            }
            var pieces: [NotePiece] = [], ids: [String] = []
            if side == .translated, index.knowsWords {
                guard let a = place(from), let b = place(to) else { return }
                (pieces, ids) = index.selection(from: a, to: b)
            } else if side == .original {
                pieces = words?.pieces(of: selection, in: index) ?? []
            }
            var paragraphID = pieces.first?.paragraphID
            if ids.isEmpty {
                for line in selection.selectionsByLine() {
                    for page in line.pages {
                        let b = line.bounds(for: page)
                        for x in [b.minX + 2, b.midX, b.maxX - 2] {
                            guard let h = hit(side: side, page: page, point: CGPoint(x: x, y: b.midY)) else { continue }
                            if paragraphID == nil { paragraphID = h.paragraphID }
                            guard h.paragraphID == paragraphID else { continue }
                            for id in h.sourceIDs where !ids.contains(id) { ids.append(id) }
                        }
                    }
                }
            }
            guard let paragraphID, !ids.isEmpty else { return }
            let ordered = index.sources.filter { $0.paragraphID == paragraphID && ids.contains($0.id) }.map(\.id)
            let quote = pieces.isEmpty ? selection.string ?? "" : pieces.map(\.text).joined(separator: " ")
            view.showBar(at: to) { action in
                AppStore.shared.annotate(action: action, paragraphID: paragraphID, sentenceIDs: ordered.isEmpty ? ids : ordered,
                                         quote: String(quote.prefix(2000)), pieces: pieces)
            }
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
            let between = gap(page, point)
            if let between { showGhost(between) } else { hideGhost() }
            guard between == nil, !view(side).pencil.active, let h = hit(side: side, page: page, point: point) else {
                if hoverKey != nil { clear(&hoverHighlights); hoverKey = nil }
                return
            }
            let key = h.paragraphID + ":" + h.sourceIDs.joined(separator: ",")
            guard key != hoverKey else { return }
            hoverKey = key
            clear(&hoverHighlights)
            let r = rects(for: h)
            paint(r.source, in: original, .hover, into: &hoverHighlights)
            paint(r.target, in: translated, .hover, into: &hoverHighlights)
        }

        func clicked(side: Side, page: PDFPage, point: CGPoint) {
            let before = opened
            shown = nil
            opened = nil
            clear(&clickHighlights)
            guard gap(page, point) == nil, let h = hit(side: side, page: page, point: point) else { return }
            let n = page.document?.index(for: page)
            let here = markAreas.filter { $0.side == side && $0.place.page == n && $0.place.contains(point) }.map(\.token)
            let r = rects(for: h)
            if let mark = PaperNotes.Mark.next(here, after: before) {
                opened = mark
                AppStore.shared.openMarks([mark])
                // Its words, as when it is opened from the panel.
                self.mark(LayoutJump(paragraphID: h.paragraphID, sentenceIDs: h.sourceIDs, note: mark, token: jumpToken))
            } else {
                paint(r.source, in: original, .chosen, into: &clickHighlights)
                paint(r.target, in: translated, .chosen, into: &clickHighlights)
            }
            // Scroll the other side to the first rectangle.
            switch side {
            case .translated: scroll(original, to: r.source.first)
            case .original: scroll(translated, to: r.target.first)
            }
        }

        private func paint(_ rects: [PageRect], in view: PDFView, _ look: WordMark.Look, into list: inout [(PDFPage, PDFAnnotation)]) {
            guard let doc = view.document else { return }
            for r in rects {
                guard let page = doc.page(at: r.page) else { continue }
                let annotation = WordMark(r.rect, look)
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

/// Two panes that always share the width half and half.
final class EqualSplitView: NSSplitView {
    /// Shadow of the left page on the right one.
    let edge = SheetEdgeView()

    override func layout() {
        super.layout()
        guard arrangedSubviews.count == 2, bounds.width > 0 else { return }
        let half = ((bounds.width - dividerThickness) / 2).rounded()
        if abs(arrangedSubviews[0].frame.width - half) > 0.5 { setPosition(half, ofDividerAt: 0) }
        edge.frame = NSRect(x: half + dividerThickness, y: 0, width: 24, height: bounds.height)
    }
}

/// PDFView that reports clicks and hovers in page coordinates.
final class SentencePDFView: PencilPDFView {
    var onClick: ((PDFPage, CGPoint) -> Void)?
    var onHover: ((PDFPage, CGPoint) -> Void)?
    /// A drag ended with text selected: the selection, and where the drag began and ended in this view.
    var onSelection: ((PDFSelection, NSPoint, NSPoint) -> Void)?
    /// A click (not a drag) that may be on a figure or between two paragraphs.
    var onTap: ((PDFPage, CGPoint) -> Void)?
    var isGap: ((PDFPage, CGPoint) -> Bool)?
    var isPicture: ((PDFPage, CGPoint) -> Bool)?
    /// Something covers this view: it does not follow the mouse.
    var resting = false
    private var tracking: NSTrackingArea?
    private var bar: SelectionBar?
    private var downAt = NSPoint.zero

    /// Where the drag that is going on began and where it is now.
    var drag: (from: NSPoint, to: NSPoint)? {
        guard let e = NSApp.currentEvent, e.type == .leftMouseDragged || e.type == .leftMouseUp, e.window === window else { return nil }
        return (downAt, convert(e.locationInWindow, from: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseDown(with event: NSEvent) {
        hideBar()
        downAt = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
        // PDFView may track the whole drag inside mouseDown, in which case mouseUp never arrives here.
        let last = NSApp.currentEvent.flatMap { $0.type == .leftMouseUp && $0.window === window ? $0.locationInWindow : nil }
        let up = (last ?? window?.mouseLocationOutsideOfEventStream).map { convert($0, from: nil) } ?? downAt
        // A drag is not a click on the sentence it began in.
        if hypot(up.x - downAt.x, up.y - downAt.y) <= 4 { report(event, handler: onClick) }
        selectionEnded(at: up)
        if event.clickCount == 1, hypot(up.x - downAt.x, up.y - downAt.y) < 4 { report(event, handler: onTap) }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        selectionEnded(at: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        hideBar()
        super.scrollWheel(with: event)
    }

    private func selectionEnded(at point: NSPoint) {
        guard bar == nil, hypot(point.x - downAt.x, point.y - downAt.y) > 4,
              let selection = currentSelection, !(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onSelection?(selection, downAt, point)
    }

    /// The small "memo / question" bar next to a selection.
    func showBar(at point: NSPoint, action: @escaping (String) -> Void) {
        hideBar()
        let bar = SelectionBar { [weak self] name in
            self?.hideBar()
            self?.clearSelection()
            action(name)
        }
        let size = bar.fittingSize
        var origin = NSPoint(x: point.x - size.width / 2, y: isFlipped ? point.y + 10 : point.y - size.height - 10)
        origin.x = min(max(8, origin.x), max(8, bounds.width - size.width - 8))
        origin.y = min(max(8, origin.y), max(8, bounds.height - size.height - 8))
        bar.frame = NSRect(origin: origin, size: size)
        addSubview(bar)
        self.bar = bar
    }

    func hideBar() {
        bar?.removeFromSuperview()
        bar = nil
    }

    override func mouseMoved(with event: NSEvent) {
        guard !resting else { return }
        super.mouseMoved(with: event)
        report(event, handler: onHover)
        report(event) { page, point in
            if self.isPicture?(page, point) == true { NSCursor.zoomIn.set() } else if self.isGap?(page, point) == true { NSCursor.pointingHand.set() }
        }
    }

    private func report(_ event: NSEvent, handler: ((PDFPage, CGPoint) -> Void)?) {
        guard let handler else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard let page = page(for: local, nearest: false) else { return }
        handler(page, convert(local, to: page))
    }
}

/// Where the compare PDFs should scroll to (a memo was clicked in the panel).
struct LayoutJump: Equatable {
    var paragraphID: String
    var sentenceIDs: [String]
    /// "memo:<id>" / "ask:<id>": mark its words instead of the sentences.
    var note: String? = nil
    var token: Int
}

/// "메모 / 질문" next to selected text in a PDF, the same choice the reader pages offer.
final class SelectionBar: NSView {
    private let action: (String) -> Void

    init(action: @escaping (String) -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = PL.cardNS.cgColor
            layer?.borderColor = PL.lineNS.cgColor
        }
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        let stack = NSStackView(views: [button(L("Note"), "memo", PL.memoNS), button(L("Ask"), "ask", PL.askNS)])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 11, bottom: 6, right: 11)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func button(_ title: String, _ name: String, _ color: NSColor) -> NSButton {
        let dot = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
            return true
        }
        let b = NSButton(title: title, image: dot, target: self, action: #selector(pressed(_:)))
        b.identifier = NSUserInterfaceItemIdentifier(name)
        b.isBordered = false
        b.imagePosition = .imageLeading
        b.font = .systemFont(ofSize: 13)
        return b
    }

    @objc private func pressed(_ sender: NSButton) { action(sender.identifier?.rawValue ?? "memo") }
}
