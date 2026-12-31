import Foundation
import PDFKit

/// A figure of a layout-preserving PDF: where it is on its page, and the paragraph that is its caption.
public struct LayoutFigure: Hashable, Sendable {
    public var id: String
    public var label: String
    public var page: Int
    /// Page space of the original PDF. The translated PDF has the figure at the same place.
    public var rect: CGRect
    public var captionID: String
    public var path: String { id + ".pdf" }
}

/// Finds the figures of a layout PDF from its captions and cuts them out, still as PDF.
public enum LayoutFigures {
    public static func find(in model: LayoutModel, pdf: PDFDocument) -> [LayoutFigure] {
        let units = Dictionary(model.units.flatMap { u in u.blockIDs.map { ($0, u.paragraphID) } }, uniquingKeysWith: { a, _ in a })
        let heads = LayoutExtractor.runningHeads(in: model.blocks, pages: model.pages), bodyFontSize = LayoutExtractor.bodyFontSize(of: model.blocks)
        var out: [LayoutFigure] = []
        for (index, blocks) in Dictionary(grouping: model.blocks, by: \.page).sorted(by: { $0.key < $1.key }) {
            let captions = blocks.compactMap { b in b.role == .caption ? PDFFigureExtractor.captionInfo(b.text, anyLength: true).map { (b, $0.0, $0.1) } : nil }
            guard captions.contains(where: { $0.1 == .figure }), let page = pdf.page(at: index) else { continue }
            let head = heads[index], place = Place(page: page, blocks: blocks.filter { $0.id != head?.id }, bodyFontSize: bodyFontSize, ceiling: head.map { $0.rect.minY - 8 } ?? page.bounds(for: .mediaBox).maxY - 20)
            // Other captions end a figure, too, and so do the tables between them.
            var taken = captions.map { (id: $0.0.id, rect: $0.0.rect) }
            for c in captions where c.1 == .table { if let table = place.layout.table(under: c.0.rect) { taken.append((c.0.id, table)) } }
            for (block, kind, number) in captions.sorted(by: { $0.0.rect.maxY < $1.0.rect.maxY }) where kind == .figure {
                // Captions side by side: so are their figures.
                let row = captions.map(\.0).filter { $0.id != block.id && $0.rect.minY < block.rect.maxY && $0.rect.maxY > block.rect.minY }
                let others = taken.filter { t in t.id != block.id && !row.contains { $0.id == t.id } }.map(\.rect)
                guard let captionID = units[block.id], let rect = place.figure(over: block, row: row.map(\.rect), taken: others) ?? place.figure(beside: block, taken: others) else { continue }
                taken.append((block.id, rect))
                out.append(LayoutFigure(id: "pdf\(out.count + 1)", label: "Figure " + number, page: index, rect: rect, captionID: captionID))
            }
        }
        // Reading order: down the left column, then down the right one.
        let sorted = out.sorted { a, b in
            if a.page != b.page { return a.page < b.page }
            let apart = a.rect.maxX <= b.rect.minX + 4 || b.rect.maxX <= a.rect.minX + 4
            return apart ? a.rect.minX < b.rect.minX : a.rect.maxY > b.rect.maxY
        }
        return sorted.enumerated().map { n, f in var f = f; f.id = "pdf\(n + 1)"; return f }
    }

    /// A page on which figures are looked for.
    private struct Place {
        let page: PDFPage
        /// All but the running head.
        let blocks: [LayoutBlock]
        /// Those of the text, not of a figure.
        let text: Set<String>
        /// Under the running head, or near the edge of the page.
        let ceiling: CGFloat
        let layout: PDFFigureExtractor.PageLayout
        private var box: CGRect { page.bounds(for: .mediaBox) }

        init(page: PDFPage, blocks: [LayoutBlock], bodyFontSize: Double, ceiling: CGFloat) {
            self.page = page; self.blocks = blocks; self.ceiling = ceiling
            layout = PDFFigureExtractor.PageLayout(page: page, bodyFontSize: bodyFontSize)
            let halves = layout.textArea.divided(atDistance: layout.textArea.width / 2, from: .minXEdge)
            let columns = layout.twoColumn ? [halves.slice, halves.remainder] : [layout.textArea]
            // On the first page the authors stand under the title, and last their addresses.
            text = Set(blocks.filter {
                LayoutExtractor.isRunningText($0, columns: columns, bodyFontSize: bodyFontSize, notes: false) || $0.page == 0 && ($0.text.contains("@") || $0.text.contains("://"))
            }.map(\.id))
        }

        /// `row`: the captions beside this one. `taken`: other captions, figures and tables.
        func figure(over caption: LayoutBlock, row: [CGRect], taken: [CGRect]) -> CGRect? {
            let c = caption.rect
            guard var region = layout.figureRegion(for: c, kind: .figure, taken: taken, toPageTop: true), ceiling > region.minY else { return nil }
            func isOuter(_ x: CGFloat) -> Bool { x < layout.textArea.minX + 4 || x > layout.textArea.maxX - 4 }
            let from = max(box.minX, region.minX - (isOuter(region.minX) ? 100 : 12)), to = min(box.maxX, region.maxX + (isOuter(region.maxX) ? 100 : 12))
            guard let raster = Raster(CGRect(x: from, y: region.minY, width: to - from, height: ceiling - region.minY), of: page) else { return nil }
            func narrow(_ from: CGFloat, _ to: CGFloat) { region = region.intersection(CGRect(x: from, y: region.minY, width: max(0, to - from), height: region.height)) }

            // A caption as wide as its column says where the column ends: nothing of the other one gets in.
            if caption.lines.count > 1, c.width > 0.8 * region.width { narrow(c.minX - 10, c.maxX + 10) }
            for other in row {
                if other.midX > c.midX { narrow(region.minX, raster.gutter(between: c, and: other, in: region)) } else { narrow(raster.gutter(between: other, and: c, in: region), region.maxX) }
            }
            region = LayoutExtractor.besideText(region, caption: caption, blocks: blocks)
            guard region.width > 20 else { return nil }
            region.size.height = min(region.maxY, ceiling) - region.minY
            region = raster.grown(region, left: isOuter(region.minX), right: isOuter(region.maxX))   // a figure can be wider than the text

            let limit = taken.filter { $0.minY > c.midY && $0.maxX > region.minX + 12 && $0.minX < region.maxX - 12 }.map(\.minY).min() ?? ceiling
            let frame = raster.box(around: region) ?? raster.rules(around: region, below: min(limit, ceiling)).flatMap { isPartOfFigure($0) ? $0 : nil }
            if let frame { region = region.union(frame) }
            guard let top = raster.ink(in: region)?.maxY else { return nil }
            region.size.height = min(region.maxY, top + 8) - region.minY
            region = belowText(region, frame: frame, column: c, raster: raster)
            return region.height >= 30 ? raster.ink(in: region) : nil
        }

        /// A narrow caption can also stand beside its figure.
        func figure(beside caption: LayoutBlock, taken: [CGRect]) -> CGRect? {
            let area = layout.textArea, c = caption.rect, isLeft = c.minX - area.minX > area.maxX - c.maxX
            let from = isLeft ? area.minX - 2 : c.maxX + 4, to = isLeft ? c.minX - 4 : area.maxX + 2
            guard c.width < 0.45 * area.width, to - from > 0.4 * area.width else { return nil }
            // Up to the text above and down to the text below, neither of which stands beside the caption.
            let walls = blocks.filter { $0.id != caption.id && $0.translate && LayoutExtractor.realWords($0.text) >= 12 }.map(\.rect) + taken
            let near = walls.filter { $0.maxX > from + 12 && $0.minX < to - 12 }
            guard !near.contains(where: { $0.minY < c.midY && $0.maxY > c.midY }) else { return nil }
            let top = min(ceiling, near.filter { $0.minY >= c.midY }.map(\.minY).min() ?? ceiling), bottom = near.filter { $0.maxY <= c.midY }.map(\.maxY).max() ?? box.minY + 40
            let region = CGRect(x: from, y: bottom + 2, width: to - from, height: top - bottom - 4)
            guard region.height > 50, let ink = Raster(region, of: page)?.ink(in: region), ink.height > 50, ink.minY < c.midY, ink.maxY > c.midY else { return nil }
            return ink
        }

        /// Between two rules stands code or a table, not the text between one figure and the next.
        private func isPartOfFigure(_ rules: CGRect) -> Bool {
            layout.isCode(rules) || !blocks.contains { text.contains($0.id) && rules.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) && $0.rect.width > 0.6 * rules.width }
        }

        /// Takes headings, authors and short paragraphs off the top of a region: text that stands on white, begins at the
        /// edge of the column, and has nothing of the figure above or beside it. What is in the `frame` stays.
        private func belowText(_ region: CGRect, frame: CGRect?, column: CGRect, raster: Raster) -> CGRect {
            var out = region
            let inside = blocks.filter { $0.rect.midY > (frame?.maxY ?? region.minY) && $0.rect.minY < region.maxY && $0.rect.maxX > region.minX && $0.rect.minX < region.maxX }
            func isAlone(_ b: LayoutBlock) -> Bool { raster.isWhite(around: b.rect) && raster.onlyText(beside: b.rect, inside.map(\.rect), in: region) }
            // The figure begins under the last text, whatever stands above that.
            if let last = inside.filter({ text.contains($0.id) && !layout.isCode($0.rect) && isAlone($0) }).map(\.rect.minY).min() {
                out.size.height = max(0, last - 2 - out.minY)
            }
            for b in inside.sorted(by: { $0.rect.maxY > $1.rect.maxY }) where b.rect.minY < out.maxY {
                let shared = min(b.rect.maxX, region.maxX) - max(b.rect.minX, region.minX)
                let atEdge = b.rect.minX < column.minX + 6, words = b.text.split(separator: " ").count
                let isText: Bool
                switch b.role {
                case .meta: isText = LayoutExtractor.realWords(b.text) > 0 || LayoutExtractor.isPageNumber(b.text)   // "t = 0" is the title of a panel
                case .heading: isText = atEdge
                case .body: isText = atEdge && shared > 0.35 * region.width
                case .figure:   // words of the figure stand further apart
                    let isDense = b.rect.height < 1.6 * CGFloat(b.fontSize) * CGFloat(LayoutExtractor.rows(of: b.lines.map(\.rect)).count)
                    isText = atEdge && (words >= 4 && shared > 0.35 * region.width && isDense || LayoutExtractor.isAppendixHeading(b))
                default: isText = false
                }
                guard isText, !layout.isCode(b.rect), out.maxY - b.rect.maxY < 45, isAlone(b) else { break }
                out.size.height = max(0, min(out.maxY, b.rect.minY - 2) - out.minY)
            }
            return out
        }
    }

    /// A region of a page in grey, for telling ink from paper.
    private struct Raster {
        let region: CGRect
        private let pixels: [UInt8], w: Int, h: Int
        private let scale: CGFloat = 2

        init?(_ region: CGRect, of page: PDFPage) {
            w = Int((region.width * scale).rounded(.up)); h = Int((region.height * scale).rounded(.up))
            guard w > 0, h > 0, let ref = page.pageRef,
                  let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            self.region = region
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: -region.minX, y: -region.minY)
            c.drawPDFPage(ref)
            guard let data = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            pixels = Array(UnsafeBufferPointer(start: data, count: w * h))
        }

        /// Rows run downwards from the top of the region.
        private func row(_ y: CGFloat) -> Int { min(h - 1, max(0, Int((region.maxY - y) * scale))) }
        private func column(_ x: CGFloat) -> Int { min(w - 1, max(0, Int((x - region.minX) * scale))) }

        /// Paper right above and below a line of text, not the ground of a box.
        func isWhite(around rect: CGRect) -> Bool {
            let from = column(rect.minX), to = max(from + 1, column(rect.maxX))
            return [rect.maxY + 1.5, rect.minY - 1.5].contains { y in
                let r = row(y) * w
                return (from..<to).filter { pixels[r + $0] > 252 }.count > (to - from) * 9 / 10
            }
        }

        /// Lines that run through the top of a region are the sides of a box around it (a prompt, an example). The region with all of
        /// the box. A box as wide as the page has its sides just outside.
        func box(around rect: CGRect) -> CGRect? {
            var r = row(rect.maxY)
            let left = column(rect.minX), right = column(rect.maxX)
            var sides = (0..<w).filter { x in (r..<min(h, r + Int(12 * scale))).allSatisfy { pixels[$0 * w + x] < 245 } }   // longer than a letter
            let inside = sides.filter { (left...right).contains($0) }
            if inside.isEmpty { guard let a = sides.first, let b = sides.last, a < left, b > right else { return nil } } else { sides = inside }
            guard sides.count < w / 10 else { return nil }
            while r > 0, sides.contains(where: { pixels[(r - 1) * w + $0] < 245 }) { r -= 1 }
            let minX = min(rect.minX, region.minX + CGFloat(sides[0]) / scale), maxX = max(rect.maxX, region.minX + CGFloat(sides[sides.count - 1] + 1) / scale)
            return CGRect(x: minX, y: rect.minY, width: maxX - minX, height: region.maxY - CGFloat(r) / scale - rect.minY)
        }

        /// Listings and tables stand between two rules as wide as the text. The region up to the upper one; a table can have one more
        /// under its first row.
        func rules(around rect: CGRect, below limit: CGFloat) -> CGRect? {
            let left = column(rect.minX - 6), right = column(rect.maxX + 6)
            func rule(_ y: Int) -> ClosedRange<Int>? {
                guard pixels[y * w + (left + right) / 2] < 245, let a = (left...right).first(where: { pixels[y * w + $0] < 245 }), let b = (left...right).last(where: { pixels[y * w + $0] < 245 }),
                      b - a > (right - left) * 6 / 10, (a...b).allSatisfy({ pixels[y * w + $0] < 245 }) else { return nil }
                return a...b
            }
            let bottom = row(rect.minY), end = row(limit)
            guard let low = stride(from: bottom, through: max(end, bottom - Int(24 * scale)), by: -1).first(where: { rule($0) != nil }), let width = rule(low) else { return nil }
            func isSame(_ y: Int) -> Bool { rule(y).map { abs($0.lowerBound - width.lowerBound) < 6 && abs($0.upperBound - width.upperBound) < 6 } ?? false }
            var top: Int?, r = low - Int(4 * scale)
            while r >= end, top.map({ $0 - r < Int(30 * scale) }) ?? true {
                let from = r
                while r >= end, isSame(r) { r -= 1 }
                if from > r, from - r < Int(3 * scale) { top = r + 1 }   // thicker is the ground of a row
                if from == r { r -= 1 }
            }
            guard let top, CGFloat(low - top) / scale > 24 else { return nil }
            return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: region.maxY - CGFloat(top) / scale + 1 - rect.minY)
        }

        /// Wider, up to the first white strip outside.
        func grown(_ rect: CGRect, left: Bool, right: Bool) -> CGRect {
            let rows = row(rect.maxY)...row(rect.minY), gap = Int(5 * scale)
            func edge(from x: Int, by step: Int) -> Int {
                var last = x, i = x
                while (0..<w).contains(i), abs(i - last) <= gap { if rows.contains(where: { pixels[$0 * w + i] < 245 }) { last = i }; i += step }
                return last
            }
            let minX = left ? min(rect.minX, region.minX + CGFloat(edge(from: column(rect.minX), by: -1)) / scale - 1) : rect.minX
            let maxX = right ? max(rect.maxX, region.minX + CGFloat(edge(from: column(rect.maxX), by: 1) + 1) / scale + 1) : rect.maxX
            return CGRect(x: minX, y: rect.minY, width: maxX - minX, height: rect.height)
        }

        /// Where the figure of one caption ends and that of the next one begins: the widest white strip near the gap between the two.
        func gutter(between a: CGRect, and b: CGRect, in rect: CGRect) -> CGFloat {
            let rows = row(rect.maxY)...row(rect.minY)
            var best = 0..<0, start: Int?
            let from = column(a.midX), to = max(from, column(b.midX)), gap = column(a.maxX)...max(column(a.maxX), column(b.minX))
            for x in from...to + 1 {
                let isWhite = x <= to && !rows.contains { pixels[$0 * w + x] < 245 }
                if isWhite, start == nil { start = x }
                if !isWhite, let s = start {
                    if x - s > best.count, s <= gap.upperBound, x > gap.lowerBound { best = s..<x }
                    start = nil
                }
            }
            return best.isEmpty ? (a.maxX + b.minX) / 2 : region.minX + CGFloat(best.lowerBound + best.upperBound) / 2 / scale
        }

        /// Nothing but text stands left and right of a line: no axis, bar or side of a box. What has one belongs to the figure.
        func onlyText(beside rect: CGRect, _ texts: [CGRect], in region: CGRect) -> Bool {
            let rows = row(min(rect.maxY, region.maxY))...row(rect.minY)
            let near = texts.filter { $0.minY < rect.maxY && $0.maxY > rect.minY }.map { column($0.minX - 3)...column($0.maxX + 3) }
            return (column(region.minX)...column(region.maxX)).allSatisfy { x in near.contains { $0.contains(x) } || !rows.contains { pixels[$0 * w + x] < 245 } }
        }

        /// The part of `rect` that is not white, with a little room around it.
        func ink(in rect: CGRect) -> CGRect? {
            var minX = w, maxX = -1, minY = h, maxY = -1
            var rows = row(rect.maxY)...row(rect.minY)
            let left = column(rect.minX), columns = left...column(rect.maxX)
            // A thin line alone at the top is the rule of the page head.
            func isBlank(_ y: Int) -> Bool { !columns.contains { pixels[y * w + $0] < 245 } }
            if let from = rows.first(where: { !isBlank($0) }), let below = (from...rows.upperBound).first(where: isBlank), below - from <= Int(3 * scale),
               (below...min(rows.upperBound, below + Int(8 * scale))).allSatisfy(isBlank) { rows = below...rows.upperBound }
            // A narrow strip cut off by the edge, with a gap after it, belongs to the other column.
            let used = columns.map { x in rows.contains { pixels[$0 * w + x] < 245 } }
            func strip(_ columns: [Bool]) -> Int {
                guard columns.prefix(3).contains(true), let end = columns.indices.first(where: { i in i > 2 && !columns[i..<min(i + Int(6 * scale), columns.count)].contains(true) }) else { return 0 }
                return end < Int(16 * scale) ? end : 0
            }
            let first = left + strip(used), end = columns.upperBound + 1 - strip(used.reversed())
            guard first < end else { return nil }
            for y in rows {
                for x in first..<end where pixels[y * w + x] < 245 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            guard maxX >= minX else { return nil }
            let found = CGRect(x: region.minX + CGFloat(minX) / scale, y: region.maxY - CGFloat(maxY + 1) / scale,
                               width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
            return found.width < 20 || found.height < 20 ? nil : found.insetBy(dx: -5, dy: -5).intersection(rect.insetBy(dx: -5, dy: -2))
        }
    }

    /// The figure alone on a page of its size: lines and letters stay what they are.
    public static func cut(_ figure: LayoutFigure, from pdf: PDFDocument, to url: URL) throws {
        var box = CGRect(origin: .zero, size: figure.rect.size)
        guard let page = pdf.page(at: figure.page)?.pageRef, let c = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        c.beginPDFPage(nil)
        c.clip(to: box)
        c.translateBy(x: -figure.rect.minX, y: -figure.rect.minY)
        c.drawPDFPage(page)
        c.endPDFPage()
        c.closePDF()
    }
}
