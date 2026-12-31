import Foundation

extension LayoutExtractor {
    /// The lines of a page in two columns, down the left one and then down the right one. PDFKit gives most pages that way. On some it goes
    /// over to the right before the left column ends, takes a line from each in turn, or leaves out the end of every line until later.
    /// Only those are put in order by their place.
    static func inReadingOrder(_ lines: [RawLine], box: CGRect) -> [RawLine] {
        let columns = columns(for: lines, box: box)
        var letters: [CGFloat: Int] = [:]
        for l in lines { letters[l.fontSize, default: 0] += l.text.count }
        guard columns.count == 2, let size = letters.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key else { return lines }
        let middle = columns[1].minX, width = columns[1].width
        func column(_ r: CGRect) -> Int { r.midX < middle ? 0 : 1 }

        /// Lines at one height.
        struct Row { var lines: [Int], rect: CGRect }
        // PDFKit cuts a line at an index and at a wide space. What touches is one line, so that a wide caption is not taken for two columns.
        var whole: [Row] = []
        for i in lines.indices.filter({ !lines[$0].vertical }).sorted(by: { lines[$0].rect.minX < lines[$1].rect.minX }) {
            let r = lines[i].rect
            if let k = whole.lastIndex(where: { abs($0.rect.midY - r.midY) < 0.5 * size && r.minX - $0.rect.maxX > -2 && r.minX - $0.rect.maxX < 0.8 * size }) { whole[k] = Row(lines: whole[k].lines + [i], rect: whole[k].rect.union(r)) } else { whole.append(Row(lines: [i], rect: r)) }
        }
        whole.removeAll { $0.rect.width < 1.2 * width && !($0.rect.minX < middle - 20 && $0.rect.maxX > middle + 20) }
        let wide = Set(whole.flatMap(\.lines))

        var rows: [Row] = []
        let letterSized = lines.indices.filter { !lines[$0].vertical && !lines[$0].tabular && !wide.contains($0) && abs(lines[$0].fontSize - size) <= 1.1 }
        for i in letterSized.sorted(by: { lines[$0].rect.midY > lines[$1].rect.midY }) {
            let r = lines[i].rect
            if let k = rows.lastIndex(where: { column($0.rect) == column(r) && abs($0.rect.midY - r.midY) < 0.35 * size }) { rows[k] = Row(lines: rows[k].lines + [i], rect: rows[k].rect.union(r)) } else { rows.append(Row(lines: [i], rect: r)) }
        }
        // Text fills its column, and unlike the cells of a table it has no wide gaps.
        rows.removeAll { row in
            row.rect.width < 0.7 * width || row.lines.reduce(0) { $0 + lines[$1].rect.width } < 0.8 * row.rect.width || row.lines.reduce(0) { $0 + realWords(lines[$1].text) } < 3
        }
        // A page of one column has some of them as well, beside a figure or in a box.
        let left = rows.filter { column($0.rect) == 0 }.count, wideText = wide.filter { !lines[$0].tabular && abs(lines[$0].fontSize - size) <= 1.1 && realWords(lines[$0].text) >= 3 }.count
        guard min(left, rows.count - left) >= max(5, wideText) else { return lines }

        // A title, or the caption of a wide figure. With text at the same height it is no such line: a figure can hold words that nobody sees.
        whole.removeAll { line in rows.contains { min($0.rect.maxY, line.rect.maxY) - max($0.rect.minY, line.rect.minY) > 0.3 * min($0.rect.height, line.rect.height) } }
        // In order: never up again in a column, and back to the left one only below a line across both.
        let inRows = Set(rows.flatMap(\.lines))
        var before: CGRect?, bottom = CGFloat.infinity, isInOrder = true
        for r in lines.indices.filter(inRows.contains).map({ lines[$0].rect }) {
            if let b = before, column(r) == column(b) ? r.midY > b.midY + 0.7 * size : column(r) < column(b) && !whole.contains(where: { $0.rect.midY > r.midY && $0.rect.midY < bottom + 2 }) { isInOrder = false; break }
            if let b = before, column(r) < column(b) { bottom = .infinity }
            before = r
            bottom = min(bottom, r.minY)
        }
        guard !isInOrder else { return lines }

        struct Item { var lines: [Int], rect: CGRect, column: Int? }   // no column: across both
        func item(_ row: Row, column: Int?) -> Item { Item(lines: row.lines.sorted { lines[$0].rect.minX < lines[$1].rect.minX }, rect: row.rect, column: column) }
        var items = rows.map { item($0, column: column($0.rect)) } + whole.map { item($0, column: nil) }
        let placed = items.count, taken = inRows.union(whole.flatMap(\.lines))
        // The rest stays together as it came: captions, equations, cells, the short last line of a paragraph. An index goes with its row.
        for i in lines.indices where !taken.contains(i) {
            let r = lines[i].rect, place = column(r)
            if !lines[i].vertical, !lines[i].tabular, lines[i].fontSize <= size + 1.1,
               let k = items.indices.prefix(rows.count).first(where: { items[$0].column == place && abs(items[$0].rect.midY - r.midY) < 0.6 * size && r.midX > items[$0].rect.minX && r.midX < items[$0].rect.maxX }) {
                items[k].lines.append(i)
                items[k].lines.sort { lines[$0].rect.minX < lines[$1].rect.minX }
            } else if items.count > placed, let k = items.indices.last, items[k].column == place, items[k].lines.last == i - 1, abs(lines[i - 1].rect.midY - r.midY) < 3 * size {
                items[k] = Item(lines: items[k].lines + [i], rect: items[k].rect.union(r), column: place)
            } else {
                items.append(Item(lines: [i], rect: r, column: place))
            }
        }
        // What stands across both columns parts the page: above it both are read before what is below.
        let parts = whole.map(\.rect.midY)
        func key(_ item: Item) -> (Int, Int, CGFloat, Int) { (2 * parts.filter { $0 > item.rect.midY }.count + (item.column == nil ? 1 : 0), item.column ?? 0, -item.rect.midY.rounded(), item.lines[0]) }
        return items.sorted { key($0) < key($1) }.flatMap { $0.lines.map { lines[$0] } }
    }
}
