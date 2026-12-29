import Foundation
import CoreGraphics
import PDFKit

// Memos on exactly the selected words of a layout-preserving paper.
//
// The translated PDF still holds the original text under the white covers, so what PDFKit says is selected there is
// a mix of both languages. Its words are therefore taken from where the renderer drew them (`LayoutRenderIndex.Line`).

extension LayoutRenderIndex {
    /// Between two drawn characters of the translation.
    struct Caret: Comparable {
        var target: Int, line: Int, character: Int
        static func < (a: Caret, b: Caret) -> Bool { (a.target, a.line, a.character) < (b.target, b.line, b.character) }
    }

    func caret(near point: CGPoint, page: Int) -> Caret? {
        var best: (Caret, CGFloat)?
        for (t, target) in targets.enumerated() {
            guard let lines = target.lines, lines.count == target.rects.count else { continue }
            for (l, place) in target.rects.enumerated() where place.page == page {
                let r = place.rect
                let away = max(r.minY - point.y, point.y - r.maxY, 0) * 3 + max(r.minX - point.x, point.x - r.maxX, 0)
                if let best, best.1 <= away { continue }
                let c = lines[l].x.indices.min { abs(lines[l].x[$0] - point.x) < abs(lines[l].x[$1] - point.x) } ?? 0
                best = (Caret(target: t, line: l, character: c), away)
            }
        }
        return best?.0
    }

    /// The words of the translation between two points (where a drag began and ended), paragraph by paragraph, and
    /// the source sentences of the first one.
    public func selection(from a: (page: Int, point: CGPoint), to b: (page: Int, point: CGPoint)) -> (pieces: [NotePiece], sentenceIDs: [String]) {
        guard var from = caret(near: a.point, page: a.page), var to = caret(near: b.point, page: b.page) else { return ([], []) }
        if to < from { swap(&from, &to) }
        var pieces: [NotePiece] = [], ids: [String] = []
        for t in from.target...to.target {
            guard let lines = targets[t].lines else { continue }
            var words = ""
            for (l, line) in lines.enumerated() {
                let here = Caret(target: t, line: l, character: 0)
                let first = here.target == from.target && l == from.line ? from.character : (here < from ? line.text.count : 0)
                let last = here.target == to.target && l == to.line ? to.character : (here > to ? 0 : line.text.count)
                if first < last { words += line.text.dropFirst(first).prefix(last - first) }
            }
            guard !NotePiece.key(words).isEmpty else { continue }
            let id = targets[t].paragraphID
            if id == (pieces.first?.paragraphID ?? id) { for s in sourceIDs(for: targets[t]) where !ids.contains(s) { ids.append(s) } }
            if pieces.last?.paragraphID == id { pieces[pieces.count - 1].text += " " + words } else {
                let head = targets[..<t].filter { $0.paragraphID == id }.flatMap { $0.lines ?? [] }.map(\.text).joined()
                    + (t == from.target ? lines[..<from.line].map(\.text).joined() + String(lines[from.line].text.prefix(from.character)) : "")
                pieces.append(NotePiece(paragraphID: id, side: .ko, text: words, before: String(NotePiece.key(head).suffix(24))))
            }
        }
        for i in pieces.indices { pieces[i].text = TextNormalizer.collapseWhitespace(pieces[i].text) }
        return (pieces, ids)
    }

    /// Where those words of the translation stand; empty when they are not there (any more).
    public func places(of piece: NotePiece) -> [PageRect] {
        var key: [Character] = [], at: [(target: Int, line: Int, character: Int)] = []
        for (t, target) in targets.enumerated() where target.paragraphID == piece.paragraphID {
            for (l, line) in (target.lines ?? []).enumerated() {
                for (c, ch) in line.text.enumerated() where !NotePiece.isSkipped(ch) { key.append(ch); at.append((t, l, c)) }
            }
        }
        guard let found = NotePiece.find(piece.text, before: piece.before, in: key) else { return [] }
        var out: [PageRect] = [], last: (Int, Int)?
        for k in found {
            let (t, l, c) = at[k], place = targets[t].rects[l], x = targets[t].lines![l].x
            let right = x[c + 1]
            if last?.0 == t, last?.1 == l { out[out.count - 1].w = right - out[out.count - 1].x } else {
                out.append(PageRect(page: place.page, rect: CGRect(x: x[c], y: place.y, width: right - x[c], height: place.h)))
            }
            last = (t, l)
        }
        return out
    }

    /// True when the words can be told apart; a PDF written before 0.0.6 has to be written again for it.
    public var knowsWords: Bool { targets.isEmpty || targets.contains { $0.lines != nil } }
}

/// The words of the original PDF.
public final class PDFWords {
    private let document: PDFDocument
    private var pages: [Int: (key: [Character], offsets: [Int])] = [:]

    public init(_ document: PDFDocument) { self.document = document }

    /// PDFs write "fi" as one sign.
    static func unfold(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0xFB00...0xFB06).contains($0.value) }) else { return text }
        return text.precomposedStringWithCompatibilityMapping
    }

    private func page(_ index: Int) -> (key: [Character], offsets: [Int]) {
        if let known = pages[index] { return known }
        var key: [Character] = [], offsets: [Int] = [], offset = 0
        for c in document.page(at: index)?.string ?? "" {
            if !NotePiece.isSkipped(c) { for part in Self.unfold(String(c)) { key.append(part); offsets.append(offset) } }
            offset += String(c).utf16.count
        }
        pages[index] = (key, offsets)
        return (key, offsets)
    }

    /// The words of a selection, paragraph by paragraph. What stands on two pages becomes two pieces, because a
    /// page's head and foot come between.
    public func pieces(of selection: PDFSelection, in index: LayoutRenderIndex) -> [NotePiece] {
        var out: [(piece: NotePiece, page: Int)] = []
        for line in selection.selectionsByLine() {
            for page in line.pages where line.numberOfTextRanges(on: page) > 0 {
                let n = document.index(for: page), b = line.bounds(for: page)
                let source = [b.midX, b.minX + 2, b.maxX - 2].lazy.compactMap { index.source(at: CGPoint(x: $0, y: b.midY), page: n) }.first
                guard let id = source?.paragraphID, let words = line.string, !NotePiece.key(words).isEmpty else { continue }
                if let i = out.lastIndex(where: { $0.piece.paragraphID == id && $0.page == n }) { out[i].piece.text += " " + words; continue }
                let start = line.range(at: 0, on: page).location
                let (key, offsets) = self.page(n)
                let head = key[..<(offsets.firstIndex { $0 >= start } ?? 0)].suffix(24)
                out.append((NotePiece(paragraphID: id, side: .src, text: words, before: String(head)), n))
            }
        }
        // A word broken at the end of a line is one word.
        return out.map { var p = $0.piece; p.text = TextNormalizer.collapseWhitespace(Self.unfold(p.text)); return p }
    }

    public func places(of piece: NotePiece, in index: LayoutRenderIndex) -> [PageRect] {
        let rects = index.sources.filter { $0.paragraphID == piece.paragraphID }.flatMap(\.rects)
        let before = NotePiece.key(Self.unfold(piece.before))
        for n in Set(rects.map(\.page)).sorted() {
            guard let page = document.page(at: n) else { continue }
            let (key, offsets) = self.page(n)
            let inside = NotePiece.matches(Self.unfold(piece.text), in: key).filter { m in
                let b = page.characterBounds(at: offsets[m.lowerBound])
                return rects.contains { $0.page == n && $0.contains(CGPoint(x: b.midX, y: b.midY), tolerance: 3) }
            }
            guard let best = NotePiece.best(inside, before: before, in: key) else { continue }
            let start = offsets[best.lowerBound], end = offsets[best.upperBound - 1] + 1
            guard let selection = page.selection(for: NSRange(location: start, length: end - start)) else { continue }
            let places = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0.5 && $0.height > 0.5 }
            if !places.isEmpty { return places.map { PageRect(page: n, rect: $0) } }
        }
        return []
    }
}
