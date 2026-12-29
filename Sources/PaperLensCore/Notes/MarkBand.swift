import CoreGraphics

/// A stretch of highlighter on one line of a PDF page. The same rules as `bands` in Reader/marks.js, which draws them
/// in the reader: where a memo and a question share words, the memo has the upper half and the question the lower one.
public struct MarkBand: Hashable, Sendable {
    public enum Part: Sendable { case whole, upper, lower }
    public var page: Int
    /// The words, over the whole height of their line.
    public var rect: CGRect
    public var part: Part
    /// Nothing of the same mark is right before (after) it on this line.
    public var start: Bool
    public var end: Bool

    /// The bands of one mark. `shared`: the words of the marks of the other kind; `part`: what is left where they meet.
    public static func cut(_ own: [PageRect], shared: [PageRect], part: Part) -> [MarkBand] {
        var out: [MarkBand] = []
        for o in own {
            let r = o.rect
            let others = shared.filter { $0.page == o.page && overlap($0.rect, r) && $0.rect.minX < r.maxX - 0.5 && r.minX < $0.rect.maxX - 0.5 }
                .map { (max(r.minX, $0.rect.minX), min(r.maxX, $0.rect.maxX)) }.sorted { $0.0 < $1.0 }
            var at = r.minX
            func add(_ to: CGFloat, _ part: Part) {
                guard to > at + 0.01 else { return }
                out.append(MarkBand(page: o.page, rect: CGRect(x: at, y: r.minY, width: to - at, height: r.height), part: part, start: true, end: true))
                at = to
            }
            for (from, to) in others { add(from, .whole); add(to, part) }
            add(r.maxX, .whole)
        }
        for i in out.indices.dropFirst() where out[i].page == out[i - 1].page && overlap(out[i].rect, out[i - 1].rect)
            && abs(out[i].rect.minX - out[i - 1].rect.maxX) < 1 {
            out[i - 1].end = false
            out[i].start = false
        }
        return out
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxY, b.maxY) - max(a.minY, b.minY) > 0.5 * min(a.height, b.height)
    }
}
