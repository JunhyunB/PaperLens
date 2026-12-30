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
        let heads = LayoutExtractor.runningHeads(in: model.blocks, pages: model.pages)
        var out: [LayoutFigure] = []
        for (index, blocks) in Dictionary(grouping: model.blocks, by: \.page).sorted(by: { $0.key < $1.key }) {
            let captions = blocks.compactMap { b in b.role == .caption ? PDFFigureExtractor.captionInfo(b.text).map { (b, $0.0, $0.1) } : nil }
            guard captions.contains(where: { $0.1 == .figure }), let page = pdf.page(at: index) else { continue }
            let layout = PDFFigureExtractor.PageLayout(page: page)
            // Other captions end a figure, too, and so do the tables between them.
            var taken = captions.map(\.0.rect) + captions.filter { $0.1 == .table }.compactMap { layout.figureRegion(for: $0.0.rect, kind: .table) }
            for (block, kind, number) in captions.sorted(by: { $0.0.rect.maxY < $1.0.rect.maxY }) where kind == .figure {
                guard let captionID = units[block.id], var region = layout.figureRegion(for: block.rect, kind: .figure, taken: taken.filter { $0 != block.rect }, toPageTop: true) else { continue }
                // A caption as wide as its column says where the column ends: nothing of the other one gets in.
                if block.rect.width > 0.8 * region.width {
                    region = region.intersection(CGRect(x: block.rect.minX - 10, y: region.minY, width: block.rect.width + 20, height: region.height))
                }
                region = LayoutExtractor.besideText(region, caption: block, blocks: blocks)
                let head = heads[index], ceiling = head.map { $0.rect.minY - 8 } ?? page.bounds(for: .mediaBox).maxY - 20
                guard ceiling > region.minY, let raster = Raster(CGRect(x: region.minX, y: region.minY, width: region.width, height: ceiling - region.minY), of: page) else { continue }
                region.size.height = raster.boxTop(at: min(region.maxY, ceiling)) - region.minY
                guard let top = raster.ink(in: region)?.maxY else { continue }
                region.size.height = min(region.maxY, top + 8) - region.minY
                region = belowText(region, blocks: blocks.filter { $0.id != block.id && $0.id != head?.id }, column: block.rect, raster: raster)
                guard region.height >= 30, let inked = raster.ink(in: region) else { continue }
                taken.append(inked)
                out.append(LayoutFigure(id: "pdf\(out.count + 1)", label: "Figure " + number, page: index, rect: inked, captionID: captionID))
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

    /// Takes headings, authors and short paragraphs off the top of a region: text that stands on white, begins at the
    /// edge of the column, and has nothing of the figure above or beside it.
    private static func belowText(_ region: CGRect, blocks: [LayoutBlock], column: CGRect, raster: Raster) -> CGRect {
        var out = region
        let inside = blocks.filter { $0.rect.midY > region.minY && $0.rect.minY < region.maxY && $0.rect.maxX > region.minX && $0.rect.minX < region.maxX }
        for b in inside.sorted(by: { $0.rect.maxY > $1.rect.maxY }) {
            let shared = min(b.rect.maxX, region.maxX) - max(b.rect.minX, region.minX)
            let atEdge = b.rect.minX < column.minX + 6, words = b.text.split(separator: " ").count
            let isText: Bool
            switch b.role {
            case .meta: isText = true
            case .heading: isText = atEdge
            case .body: isText = atEdge && shared > 0.35 * region.width
            case .figure: isText = atEdge && (words >= 4 && shared > 0.35 * region.width || LayoutExtractor.isAppendixHeading(b))
            default: isText = false
            }
            guard isText, out.maxY - b.rect.maxY < 45, raster.isWhite(around: b.rect), raster.onlyText(beside: b.rect, inside.map(\.rect)) else { break }
            out.size.height = max(0, min(out.maxY, b.rect.minY - 2) - out.minY)
        }
        return out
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

        /// Lines that run through the top of a region are the sides of a box around it (a prompt, an example). Where they end.
        func boxTop(at y: CGFloat) -> CGFloat {
            var r = row(y)
            let sides = (0..<w).filter { x in (r..<min(h, r + 6)).allSatisfy { pixels[$0 * w + x] < 245 } }
            guard !sides.isEmpty, sides.count < w / 10 else { return y }
            while r > 0, sides.contains(where: { pixels[(r - 1) * w + $0] < 245 }) { r -= 1 }
            return region.maxY - CGFloat(r) / scale
        }

        /// Nothing but text stands left and right of a line: no axis, bar or side of a box. What has one belongs to the figure.
        func onlyText(beside rect: CGRect, _ texts: [CGRect]) -> Bool {
            let rows = row(rect.maxY)...row(rect.minY)
            let near = texts.filter { $0.minY < rect.maxY && $0.maxY > rect.minY }.map { column($0.minX - 3)...column($0.maxX + 3) }
            return (0..<w).allSatisfy { x in near.contains { $0.contains(x) } || !rows.contains { pixels[$0 * w + x] < 245 } }
        }

        /// The part of `rect` that is not white, with a little room around it.
        func ink(in rect: CGRect) -> CGRect? {
            var minX = w, maxX = -1, minY = h, maxY = -1
            var rows = row(rect.maxY)...row(rect.minY)
            // A thin line alone at the top is the rule of the page head.
            func isBlank(_ y: Int) -> Bool { !(0..<w).contains { pixels[y * w + $0] < 245 } }
            if let from = rows.first(where: { !isBlank($0) }), let below = (from...rows.upperBound).first(where: isBlank), below - from <= Int(3 * scale),
               (below...min(rows.upperBound, below + Int(8 * scale))).allSatisfy(isBlank) { rows = below...rows.upperBound }
            // A narrow strip cut off by the edge, with a gap after it, belongs to the other column.
            let used = (0..<w).map { x in rows.contains { pixels[$0 * w + x] < 245 } }
            func strip(_ columns: [Bool]) -> Int {
                guard columns.prefix(3).contains(true), let end = columns.indices.first(where: { i in i > 2 && !columns[i..<min(i + Int(6 * scale), columns.count)].contains(true) }) else { return 0 }
                return end < Int(16 * scale) ? end : 0
            }
            let first = strip(used), end = w - strip(used.reversed())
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
