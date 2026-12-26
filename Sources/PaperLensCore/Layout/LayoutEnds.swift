import Foundation
import CoreGraphics

/// Where the paragraphs of a layout PDF end, for the line "여기까지 읽음". The line lies under the last block of
/// a paragraph, as wide as its column. Paragraphs of a PDF often touch, so the words stand in the margin beside it.
public struct LayoutEnds: Sendable {
    public struct End: Hashable, Sendable {
        public var paragraphID: String
        public var page: Int
        public var y: CGFloat
        public var left: CGFloat
        public var right: CGFloat
        /// Free height between this paragraph and the next one.
        public var room: CGFloat
        /// The margin with the words: the outer one of a column.
        public var wordsAtLeft: Bool
        /// Width of that margin.
        public var margin: CGFloat
    }

    public private(set) var ends: [End] = []
    /// Blocks up to the end of each paragraph, on the page where it ends.
    private var read: [String: [CGRect]] = [:]

    public init(_ model: LayoutModel, title: String) {
        var at: [String: Int] = [:]
        for (i, b) in model.blocks.enumerated() { at[b.id] = i }
        let pages = Dictionary(grouping: model.blocks.indices) { model.blocks[$0].page }
        let widths = Dictionary(model.pages.map { ($0.index, CGFloat($0.width)) }, uniquingKeysWith: { a, _ in a })
        for unit in model.units where unit.paragraphID != title {
            guard let i = unit.blockIDs.last.flatMap({ at[$0] }), let width = widths[model.blocks[i].page] else { continue }
            let block = model.blocks[i], r = block.rect
            let others = (pages[block.page] ?? []).filter { $0 != i }
            let column = others.map { model.blocks[$0] }.filter { $0.rect.minX < r.maxX && $0.rect.maxX > r.minX }
            // A short line takes the width of the text next to it, but not of text that runs across both columns.
            let level = others.map { model.blocks[$0].rect }.filter { $0.minY < r.maxY && $0.maxY > r.minY }
            let near = column.filter { b in
                b.role == .body && b.rect.width >= r.width && (abs(b.rect.minX - r.minX) < 24 || abs(b.rect.midX - r.midX) < 6)
                    && !level.contains { $0.minX < b.rect.maxX && $0.maxX > b.rect.minX }
            }.min { abs($0.rect.midY - r.midY) < abs($1.rect.midY - r.midY) }
            let left = min(r.minX, near?.rect.minX ?? r.minX), right = max(r.maxX, near?.rect.maxX ?? r.maxX)
            let below = column.map(\.rect.maxY).filter { $0 <= r.minY + 3 }.max()
            let room = max(0, below.map { r.minY - $0 } ?? 24)
            let atLeft = (left + right) / 2 < width * 0.55
            ends.append(End(paragraphID: unit.paragraphID, page: block.page, y: r.minY - min(room, 16) / 2, left: left, right: right, room: room,
                            wordsAtLeft: atLeft, margin: atLeft ? left : width - right))
            read[unit.paragraphID] = others.filter { $0 < i }.map { model.blocks[$0].rect } + [r]
        }
    }

    public func end(of id: String) -> End? { ends.first { $0.paragraphID == id } }

    /// What was read on the page with the line. The pages before it were read as a whole.
    public func readBlocks(of id: String) -> [CGRect] { read[id] ?? [] }

    /// The end a pointer means: between two paragraphs, or in the margin beside them, where there is more to aim at.
    public func end(at p: CGPoint, page: Int) -> End? {
        let here = ends.filter { $0.page == page }
        func nearest(_ list: [End]) -> End? { list.min { abs($0.y - p.y) < abs($1.y - p.y) } }
        if let e = nearest(here.filter { p.x >= $0.left && p.x <= $0.right }), abs(e.y - p.y) <= max(2.5, min(e.room / 2, 14)) { return e }
        return nearest(here.filter {
            let gap = $0.wordsAtLeft ? $0.left - p.x : p.x - $0.right
            return gap > 3 && gap < 60 && abs($0.y - p.y) < 40
        })
    }

    /// The end nearest to a height, in the column at `p` when there is one.
    public func nearest(to p: CGPoint, page: Int) -> End? {
        let here = ends.filter { $0.page == page }
        let column = here.filter { p.x >= $0.left && p.x <= $0.right }
        return (column.isEmpty ? here : column).min { abs($0.y - p.y) < abs($1.y - p.y) }
    }
}
