import Foundation
import PDFKit
import CoreText
import AppKit

/// Draws the translated PDF: every page of the original, with each translated unit's rectangles
/// painted over and refilled with the translation (shrunk until it fits), and writes the render
/// index that maps sentences to rectangles on both sides.
public enum TranslatedPDFRenderer {
    public static let version = "render-4"
    public static let pdfFileName = "translated.pdf"

    public struct Options: Sendable {
        public var language = TargetLanguage.ko
        var fontName: String {
            switch language {
            case .ko: return "AppleSDGothicNeo-Regular"
            case .ja: return "HiraginoSans-W3"
            case .zhHans: return "PingFangSC-Regular"
            case .zhHant: return "PingFangTC-Regular"
            case .es, .fr, .de: return "HelveticaNeue"
            }
        }
        var boldFontName: String {
            switch language {
            case .ko: return "AppleSDGothicNeo-Bold"
            case .ja: return "HiraginoSans-W6"
            case .zhHans: return "PingFangSC-Semibold"
            case .zhHant: return "PingFangTC-Semibold"
            case .es, .fr, .de: return "HelveticaNeue-Bold"
            }
        }
        public var mathFontName = "TimesNewRomanPS-ItalicMT"
        /// The translation takes more room than the English: start a little smaller than the original size.
        public var initialScale = 0.96
        public var minScale = 0.62
        public var scaleStep = 0.04
        /// Draw sentence rectangles (debugging).
        public var debug = false

        public init() {}
    }

    public struct Result: Sendable {
        public var pages = 0
        public var rendered: [String] = []
        public var overflow: [String] = []
        public var untranslated: [String] = []
    }

    public enum RenderError: Error, LocalizedError {
        case unreadable(String)
        case cannotCreate(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let p): return L("Couldn't open the PDF: \(p)")
            case .cannotCreate(let p): return L("Couldn't make the PDF: \(p)")
            }
        }
    }

    // MARK: - Entry point

    @discardableResult
    public static func render(document doc: PaperDocument, layout: LayoutModel, pdfURL: URL, directory: URL,
                              options: Options = Options()) throws -> Result {
        guard let pdf = PDFDocument(url: pdfURL) else { throw RenderError.unreadable(pdfURL.path) }
        let layout = evenlySpaced(layout)
        var result = Result()
        var options = options
        options.language = doc.translation.language
        let allBlocks = apart(layout.blocks, in: pdf)
        let byID = Dictionary(uniqueKeysWithValues: allBlocks.map { ($0.id, $0) })
        let paragraphs = Dictionary(uniqueKeysWithValues: doc.paper.translatableParagraphs().map { ($0.id, $0) })

        // 1. Lay out every translated unit (CoreText frames per block rectangle).
        var laidOut: [LaidOutUnit] = []
        var framesByPage: [Int: [(LaidOutUnit, Int)]] = [:]   // page -> (unit, frame index)
        for unit in layout.units {
            let blocks = unit.blockIDs.compactMap { byID[$0] }
            guard !blocks.isEmpty, let paragraph = paragraphs[unit.paragraphID],
                  let t = doc.translation.paragraphs[unit.paragraphID], t.status == .done,
                  t.sourceHash == Hashing.sha256(paragraph.text), !t.sentences.isEmpty else {
                result.untranslated.append(unit.paragraphID)
                continue
            }
            let lu = layoutUnit(unit, blocks: blocks, paragraph: paragraph, translated: t, inlineMath: doc.paper.inlineMath,
                                allBlocks: allBlocks, options: options)
            laidOut.append(lu)
            if lu.overflow { result.overflow.append(unit.paragraphID) }
            result.rendered.append(unit.paragraphID)
            for (i, f) in lu.frames.enumerated() { framesByPage[f.page, default: []].append((lu, i)) }
        }

        // 2. Draw the PDF.
        let outURL = directory.appendingPathComponent(pdfFileName)
        let tmpURL = directory.appendingPathComponent(".translated.pdf.tmp")
        try? FileManager.default.removeItem(at: tmpURL)
        guard let consumer = CGDataConsumer(url: tmpURL as CFURL) else { throw RenderError.cannotCreate(tmpURL.path) }
        let firstBox = pdf.page(at: 0)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        var mediaBox = firstBox
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { throw RenderError.cannotCreate(tmpURL.path) }
        let backgrounds = BackgroundSampler(document: pdf)

        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { continue }
            var box = page.bounds(for: .mediaBox)
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
            ctx.saveGState()
            ctx.setFillColor(CGColor.white)
            ctx.fill(box)
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()

            let frames = framesByPage[index] ?? []
            // Cover the original text of every rendered block on this page.
            for (lu, i) in frames {
                let f = lu.frames[i]
                let cover = f.cover
                ctx.setFillColor(backgrounds.color(for: f.block, page: page))
                ctx.fill(cover)
            }
            for (lu, i) in frames {
                let f = lu.frames[i]
                ctx.saveGState()
                ctx.textMatrix = .identity
                ctx.clip(to: f.rect.insetBy(dx: -2, dy: -2))
                CTFrameDraw(f.frame, ctx)
                ctx.restoreGState()
                ctx.setFillColor(.black)
                for (formula, place) in formulas(in: f) { FormulaSetter.shared.draw(formula.piece, at: place, size: formula.size, in: ctx) }
                if options.debug {
                    ctx.setStrokeColor(CGColor(red: 0, green: 0.4, blue: 1, alpha: 0.6))
                    ctx.setLineWidth(0.4)
                    ctx.stroke(f.rect)
                }
            }
            if options.debug {
                ctx.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.6))
                ctx.setLineWidth(0.3)
                for lu in laidOut { for t in lu.targets { for r in t.rects where r.page == index { ctx.stroke(r.rect) } } }
            }
            ctx.endPDFPage()
            result.pages += 1
        }
        ctx.closePDF()
        try? FileManager.default.removeItem(at: outURL)
        try FileManager.default.moveItem(at: tmpURL, to: outURL)

        // 3. Index: sources (original PDF) and targets (translated PDF).
        var sources: [LayoutRenderIndex.Source] = []
        var targets: [LayoutRenderIndex.Target] = []
        var units: [String: LayoutRenderIndex.UnitInfo] = [:]
        let pageStrings = (0..<pdf.pageCount).map { (pdf.page(at: $0)?.string ?? "") as NSString }
        let starts = Dictionary(grouping: layout.blocks, by: \.page).mapValues { $0.flatMap(\.lines).map(\.location).filter { $0 >= 0 } }
        for lu in laidOut {
            targets.append(contentsOf: lu.targets)
            units[lu.unit.paragraphID] = LayoutRenderIndex.UnitInfo(rects: lu.blocks.map(\.pageRect), scale: lu.scale, overflow: lu.overflow)
            if let paragraph = paragraphs[lu.unit.paragraphID] {
                sources.append(contentsOf: sourceRects(paragraph: paragraph, blocks: lu.blocks, pdf: pdf, pageStrings: pageStrings, starts: starts))
            }
        }
        let index = LayoutRenderIndex(version: version, translationStamp: doc.translationStamp,
                                      sources: sources, targets: targets, units: units)
        try index.save(to: directory)
        return result
    }

    // MARK: - Paragraphs beside equations

    /// A line with an index or a root in it is taller than its words, so the box of a paragraph can reach into the equation above
    /// or below it, and painting the paragraph over would cut the equation. It ends in the white between the two instead.
    static func apart(_ blocks: [LayoutBlock], in pdf: PDFDocument) -> [LayoutBlock] {
        let kept = Dictionary(grouping: blocks.filter { !$0.translate && [.math, .table, .figure].contains($0.role) }, by: \.page)
        var pages: [Int: PageInk] = [:]
        return blocks.map { block in
            guard block.translate, let others = kept[block.page] else { return block }
            let r = block.rect
            let near = others.map(\.rect).filter { $0.intersects(r.insetBy(dx: 0, dy: -1.5)) }
            let below = near.contains { $0.midY < r.minY }, above = near.contains { $0.midY > r.maxY }
            guard below || above, let page = pdf.page(at: block.page), let ink = pages[block.page] ?? PageInk(page) else { return block }
            pages[block.page] = ink
            let rows = block.lines.map(\.rect)
            var bottom = r.minY, top = r.maxY
            if below, let last = rows.min(by: { $0.minY < $1.minY }), last.midY > r.minY - 1.5, let gap = ink.gap(x: r.minX...r.maxX, y: (r.minY - 1.5)...last.midY) {
                bottom = max(bottom, gap.lowerBound + min(1.5, gap.upperBound - gap.lowerBound))
            }
            if above, let first = rows.max(by: { $0.maxY < $1.maxY }), first.midY < r.maxY + 1.5, let gap = ink.gap(x: r.minX...r.maxX, y: first.midY...(r.maxY + 1.5)) {
                top = min(top, gap.upperBound - min(1.5, gap.upperBound - gap.lowerBound))
            }
            guard top - bottom > 0.5 * r.height else { return block }
            var out = block
            out.rect = CGRect(x: r.minX, y: bottom, width: r.width, height: top - bottom)
            return out
        }
    }

    /// A page in grey.
    struct PageInk {
        static let scale: CGFloat = 2
        let box: CGRect
        let width: Int, height: Int
        let grey: [UInt8]

        init?(_ page: PDFPage) {
            box = page.bounds(for: .mediaBox)
            width = Int(box.width * Self.scale)
            height = Int(box.height * Self.scale)
            guard width > 0, height > 0, let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.scaleBy(x: Self.scale, y: Self.scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .mediaBox, to: ctx)
            guard let data = ctx.data else { return nil }
            grey = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
        }

        func isPrinted(in rect: CGRect) -> Bool {
            let r = rect.intersection(box)
            guard !r.isNull, r.width > 1, r.height > 1 else { return false }
            let left = Int((r.minX - box.minX) * Self.scale), right = min(width, Int((r.maxX - box.minX) * Self.scale))
            return (Int((r.minY - box.minY) * Self.scale)..<min(height, Int((r.maxY - box.minY) * Self.scale))).contains { row in
                grey[((height - 1 - row) * width + left)..<((height - 1 - row) * width + right)].contains { $0 < 190 }
            }
        }

        /// The widest band between two heights in which nothing is printed.
        func gap(x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) -> ClosedRange<CGFloat>? {
            let left = max(0, Int((x.lowerBound - box.minX) * Self.scale)), right = min(width - 1, Int((x.upperBound - box.minX) * Self.scale))
            let low = max(0, Int((y.lowerBound - box.minY) * Self.scale)), high = min(height - 1, Int((y.upperBound - box.minY) * Self.scale))
            guard left < right, low < high else { return nil }
            var best = 0..<0, start = low
            for row in low...(high + 1) {
                var blank = false
                if row <= high {
                    let line = grey[((height - 1 - row) * width + left)...((height - 1 - row) * width + right)]
                    blank = line.max()! - line.min()! < 40
                }
                if blank { continue }
                if row - start > best.count { best = start..<row }
                start = row + 1
            }
            guard best.count >= 2 else { return nil }
            return (box.minY + CGFloat(best.lowerBound) / Self.scale)...(box.minY + CGFloat(best.upperBound) / Self.scale)
        }
    }

    // MARK: - Unit layout

    struct PlacedFrame {
        var block: LayoutBlock
        var page: Int
        var rect: CGRect
        var cover: CGRect
        var frame: CTFrame
    }

    struct LaidOutUnit {
        var unit: LayoutUnit
        var blocks: [LayoutBlock]
        var frames: [PlacedFrame]
        var targets: [LayoutRenderIndex.Target]
        var scale: Double
        var overflow: Bool
    }

    struct UnitText {
        var attributed: NSAttributedString
        /// Translated sentence index -> UTF-16 range in `attributed`.
        var sentenceRanges: [(Int, NSRange)]
    }

    /// A run of the unit's blocks that is filled with its own translated sentences. A paragraph
    /// interrupted by a display equation becomes two segments when a sentence ends at the break, so
    /// the text after the equation stays after it.
    struct FlowSegment {
        var blocks: [LayoutBlock]
        var sentenceIndices: [Int]
    }

    static func layoutUnit(_ unit: LayoutUnit, blocks: [LayoutBlock], paragraph: Paragraph, translated t: TranslatedParagraph,
                           inlineMath: [String: String], allBlocks: [LayoutBlock], options: Options) -> LaidOutUnit {
        let segments = flowSegments(blocks: blocks, paragraph: paragraph, translated: t, allBlocks: allBlocks)
        let extensions = segments.map { freeSpaceBelow($0.blocks[$0.blocks.count - 1], among: allBlocks) }
        // A heading of one line may be longer than the English one: it takes the room beside it before it breaks.
        let lines = segments.map { segment -> CGRect? in
            guard segment.blocks.count == 1, let block = segment.blocks.first, block.lines.count == 1, block.role == .heading || block.centered else { return nil }
            let text = unitText(t, indices: segment.sentenceIndices, blocks: segment.blocks, inlineMath: inlineMath, scale: options.initialScale, options: options)
            let needed = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text.attributed), nil, nil, nil)) + 2
            return needed > block.rect.width ? widened(block, to: needed, among: allBlocks) : nil
        }
        var scale = options.initialScale
        var extended = false
        var best: (frames: [PlacedFrame], texts: [UnitText], fits: Bool)? = nil

        while true {
            var allFrames: [PlacedFrame] = []
            var texts: [UnitText] = []
            var allFit = true
            for (si, segment) in segments.enumerated() {
                let text = unitText(t, indices: segment.sentenceIndices, blocks: segment.blocks, inlineMath: inlineMath, scale: scale, options: options)
                texts.append(text)
                let framesetter = CTFramesetterCreateWithAttributedString(text.attributed)
                var start = 0
                let total = text.attributed.length
                for (i, block) in segment.blocks.enumerated() {
                    var rect = (lines[si] ?? block.rect).insetBy(dx: -0.5, dy: 0)
                    rect.origin.y -= 0.5; rect.size.height += 1
                    // A block of one line has less height than a line needs, and would stay empty.
                    let line = CGFloat(segment.blocks[0].linePitch * scale) + 0.5
                    if rect.height < line { rect.origin.y -= line - rect.height; rect.size.height = line }
                    if i == segment.blocks.count - 1, extended { rect.origin.y -= extensions[si]; rect.size.height += extensions[si] }
                    let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: 0), CGPath(rect: rect, transform: nil), nil)
                    allFrames.append(PlacedFrame(block: block, page: block.page, rect: rect, cover: block.rect.insetBy(dx: -1.5, dy: -1.5), frame: frame))
                    // Blocks after the end of the translation stay empty, but their English is painted over all the same.
                    guard start < total else { continue }
                    let visible = CTFrameGetVisibleStringRange(frame)
                    start = visible.location + visible.length
                }
                if start < total { allFit = false }
            }
            best = (allFrames, texts, allFit)
            if allFit { break }
            if scale - options.scaleStep >= options.minScale - 1e-9 { scale -= options.scaleStep; continue }
            if !extended, extensions.contains(where: { $0 > 2 }) { extended = true; scale = options.initialScale; continue }
            break
        }
        let (frames, texts, fits) = best!
        var targets: [LayoutRenderIndex.Target] = []
        var frameCursor = 0
        for (si, segment) in segments.enumerated() {
            let count = min(segment.blocks.count, frames.count - frameCursor)
            let segFrames = Array(frames[frameCursor..<(frameCursor + count)])
            frameCursor += count
            targets.append(contentsOf: targetRects(frames: segFrames, text: texts[si], unit: unit, translated: t))
        }
        return LaidOutUnit(unit: unit, blocks: blocks, frames: frames, targets: targets, scale: scale, overflow: !fits)
    }

    /// Splits the unit's blocks where another block (an equation, a figure) sits between two of
    /// them on the page and no source sentence runs across that break.
    static func flowSegments(blocks: [LayoutBlock], paragraph: Paragraph, translated t: TranslatedParagraph,
                             allBlocks: [LayoutBlock]) -> [FlowSegment] {
        let all = Array(t.sentences.indices)
        guard blocks.count > 1, t.alignment == .sentence, !t.sentences.contains(where: { $0.src.isEmpty }) else {
            return [FlowSegment(blocks: blocks, sentenceIndices: all)]
        }
        // Unit text with each block's start offset (same joining as the import).
        var text = ""
        var starts: [Int] = []
        for b in blocks {
            if text.hasSuffix("-"), let f = b.text.first, f.isLowercase { text.removeLast() } else if !text.isEmpty { text += " " }
            starts.append(text.utf16.count)
            text += b.text
        }
        func blockIndex(at offset: Int) -> Int { max(0, (starts.lastIndex { $0 <= offset } ?? 0)) }
        let normalized = NormalizedText(text)
        var startBlock: [String: Int] = [:]
        var endBlock: [String: Int] = [:]
        var cursor = 0
        var lastBlock = 0
        for s in paragraph.sentences {
            let query = TextNormalizer.collapseWhitespace(s.text.replacingOccurrences(of: "⟦m\\d+⟧", with: " ", options: .regularExpression))
            var hit: NSRange? = nil
            for attempt in PDFTextLocator.attempts(for: query) {
                if let r = normalized.find(attempt, after: cursor) { hit = r; break }
            }
            if let hit {
                startBlock[s.id] = blockIndex(at: hit.location)
                endBlock[s.id] = blockIndex(at: hit.location + hit.length - 1)
                cursor = hit.location + hit.length
                lastBlock = endBlock[s.id]!
            } else {
                startBlock[s.id] = lastBlock
                endBlock[s.id] = lastBlock
            }
        }
        if let places = normalized.places(of: paragraph.sentences) {
            var last = 0
            for (s, place) in zip(paragraph.sentences, places) {
                startBlock[s.id] = place.map { blockIndex(at: $0.location) } ?? last
                endBlock[s.id] = place.map { blockIndex(at: $0.location + $0.length - 1) } ?? last
                last = endBlock[s.id]!
            }
        }
        // Boundaries that may split: interrupted on the page and not crossed by any sentence.
        var splitAfter = Set<Int>()
        for i in 0..<(blocks.count - 1) {
            let a = blocks[i], b = blocks[i + 1]
            guard a.page == b.page, isInterrupted(a, b, among: allBlocks) else { continue }
            let crossed = paragraph.sentences.contains { (startBlock[$0.id] ?? 0) <= i && (endBlock[$0.id] ?? 0) >= i + 1 }
            if !crossed { splitAfter.insert(i) }
        }
        guard !splitAfter.isEmpty else { return [FlowSegment(blocks: blocks, sentenceIndices: all)] }
        var segments: [FlowSegment] = []
        var current: [LayoutBlock] = []
        for (i, b) in blocks.enumerated() {
            current.append(b)
            if splitAfter.contains(i) { segments.append(FlowSegment(blocks: current, sentenceIndices: [])); current = [] }
        }
        if !current.isEmpty { segments.append(FlowSegment(blocks: current, sentenceIndices: [])) }
        // Each translated sentence goes to the segment holding the block where its first source sentence starts.
        var firstBlockOfSegment: [Int] = []
        var acc = 0
        for seg in segments { firstBlockOfSegment.append(acc); acc += seg.blocks.count }
        func segmentIndex(forBlock bi: Int) -> Int { max(0, (firstBlockOfSegment.lastIndex { $0 <= bi } ?? 0)) }
        for (k, ts) in t.sentences.enumerated() {
            let bi = ts.src.compactMap { startBlock[$0] }.min() ?? 0
            segments[segmentIndex(forBlock: bi)].sentenceIndices.append(k)
        }
        return segments
    }

    /// True when some other block lies vertically between a and b in the same column.
    static func isInterrupted(_ a: LayoutBlock, _ b: LayoutBlock, among all: [LayoutBlock]) -> Bool {
        let top = max(a.rect.minY, b.rect.minY), bottom = min(a.rect.maxY, b.rect.maxY)
        // a above b (or b above a): the gap between them.
        let gapTop = a.rect.minY > b.rect.maxY ? a.rect.minY : (b.rect.minY > a.rect.maxY ? b.rect.minY : top)
        let gapBottom = a.rect.minY > b.rect.maxY ? b.rect.maxY : (b.rect.minY > a.rect.maxY ? a.rect.maxY : bottom)
        guard gapTop - gapBottom > 4 else { return false }
        for other in all where other.page == a.page && other.id != a.id && other.id != b.id {
            guard other.rect.midY < gapTop, other.rect.midY > gapBottom else { continue }
            let overlap = min(other.rect.maxX, max(a.rect.maxX, b.rect.maxX)) - max(other.rect.minX, min(a.rect.minX, b.rect.minX))
            if overlap > 10 { return true }
        }
        return false
    }

    /// The block's place, made wider within its column up to `width`: to both sides when it stands in the middle, else to the right.
    static func widened(_ block: LayoutBlock, to width: CGFloat, among all: [LayoutBlock]) -> CGRect {
        let page = all.filter { $0.page == block.page && $0.id != block.id }
        let r = block.rect
        // The paragraphs of the column it stands in, or the whole text area for a title above two columns.
        let column = page.filter { $0.role == .body && $0.lines.count > 1 && $0.rect.minX <= r.minX + 3 && $0.rect.maxX >= r.maxX - 3 }
        let area = (column.isEmpty ? page.filter { $0.role != .meta } : column).map(\.rect) + [r]
        var left = area.map(\.minX).min()!, right = area.map(\.maxX).max()!
        for other in page where other.rect.maxY > r.minY && other.rect.minY < r.maxY {
            if other.rect.minX >= r.maxX - 1 { right = min(right, other.rect.minX - 6) }
            if other.rect.maxX <= r.minX + 1 { left = max(left, other.rect.maxX + 6) }
        }
        let more = width - r.width
        let middle = (area.map(\.minX).min()! + area.map(\.maxX).max()!) / 2
        if block.centered || abs(r.midX - middle) < 4 {
            let side = max(0, min(more / 2, r.minX - left, right - r.maxX))
            return r.insetBy(dx: -side, dy: 0)
        }
        return CGRect(x: r.minX, y: r.minY, width: r.width + max(0, min(more, right - r.maxX)), height: r.height)
    }

    /// Distance from the block's bottom to the next block below it in the same column (minus a margin).
    static func freeSpaceBelow(_ block: LayoutBlock, among all: [LayoutBlock]) -> CGFloat {
        var limit = block.rect.minY - 36   // page margin fallback
        for other in all where other.page == block.page && other.id != block.id {
            guard other.rect.maxY <= block.rect.minY + 1 else { continue }
            let overlap = min(other.rect.maxX, block.rect.maxX) - max(other.rect.minX, block.rect.minX)
            guard overlap > 10 else { continue }
            limit = max(limit, other.rect.maxY)
        }
        let space = block.rect.minY - limit - 3
        return max(0, min(space, block.rect.height * 1.5))
    }

    static func unitText(_ t: TranslatedParagraph, indices: [Int], blocks: [LayoutBlock], inlineMath: [String: String], scale: Double,
                         options: Options) -> UnitText {
        let first = blocks[0]
        let size = CGFloat(first.fontSize * scale)
        let pitch = CGFloat(first.linePitch * scale)
        let fontName = (first.bold || first.role == .heading) ? options.boldFontName : options.fontName
        let font = CTFontCreateWithName(fontName as CFString, size, nil)
        let mathFont = CTFontCreateWithName(options.mathFontName as CFString, size, nil)

        // Ragged right: justified Korean with unbreakable English terms leaves ugly gaps.
        var alignment: CTTextAlignment = first.centered ? .center : .natural
        var lineBreak = CTLineBreakMode.byWordWrapping
        var minHeight = pitch, maxHeight = pitch
        var align = alignment
        let settings: [CTParagraphStyleSetting] = [
            CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: &align),
            CTParagraphStyleSetting(spec: .lineBreakMode, valueSize: MemoryLayout<CTLineBreakMode>.size, value: &lineBreak),
            CTParagraphStyleSetting(spec: .minimumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: &minHeight),
            CTParagraphStyleSetting(spec: .maximumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: &maxHeight),
        ]
        let style = CTParagraphStyleCreate(settings, settings.count)
        // For a text with a tall formula in it: that line takes the room it needs, as it does in the original. The others stay as they are.
        var none: CGFloat = 0
        let loose = settings.dropLast() + [CTParagraphStyleSetting(spec: .maximumLineSpacing, valueSize: MemoryLayout<CGFloat>.size, value: &none)]
        let looseStyle = CTParagraphStyleCreate(Array(loose), loose.count)
        let base: [NSAttributedString.Key: Any] = [
            kCTFontAttributeName as NSAttributedString.Key: font,
            kCTParagraphStyleAttributeName as NSAttributedString.Key: style,
            kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor.black,
            // Where lines may break, and which form a Chinese character has.
            kCTLanguageAttributeName as NSAttributedString.Key: options.language.rawValue,
        ]
        let mathAttrs: [NSAttributedString.Key: Any] = [kCTFontAttributeName as NSAttributedString.Key: mathFont]

        // Where the text hardly fits, no line is made taller: words would be lost at the end.
        let room = CGSize(width: blocks.map(\.rect.width).max() ?? 0, height: scale > 0.7 ? blocks.map(\.rect.height).min() ?? 0 : 0)
        var isLoose = false
        let out = NSMutableAttributedString()
        var ranges: [(Int, NSRange)] = []
        for k in indices {
            let (plain, mathRanges) = LaTeXPlainText.substitute(t.sentences[k].ko, inlineMath: inlineMath)
            guard !plain.isEmpty else { continue }
            if out.length > 0 { out.append(NSAttributedString(string: options.language.sentenceGap, attributes: base)) }
            let words = NSMutableAttributedString(string: plain, attributes: base)
            for (id, r) in zip(MathPlaceholder.ids(in: t.sentences[k].ko), mathRanges).reversed() where r.length > 0 {
                guard let formula = formula(inlineMath[id] ?? "", as: (plain as NSString).substring(with: r), font: font, pitch: pitch, room: room) else {
                    words.addAttributes(mathAttrs, range: r)
                    continue
                }
                isLoose = isLoose || formula.contains(where: \.isTall)
                // No new line between ε and "-prediction".
                if r.upperBound < plain.utf16.count, "-‐‑–".utf16.contains((plain as NSString).character(at: r.upperBound)) {
                    words.insert(NSAttributedString(string: joiner, attributes: base), at: r.upperBound)
                }
                words.replaceCharacters(in: r, with: formula.reduce(into: NSMutableAttributedString()) { $0.append($1.sign(base)) })
            }
            ranges.append((k, NSRange(location: out.length, length: words.length)))
            out.append(words)
        }
        if isLoose { out.addAttribute(kCTParagraphStyleAttributeName as NSAttributedString.Key, value: looseStyle, range: NSRange(location: 0, length: out.length)) }
        return UnitText(attributed: out, sentenceRanges: ranges)
    }

    // MARK: - Line spacing

    /// A fraction or an index makes its line taller, and a paragraph with some of them seems to have all its lines far apart: the
    /// translation would be drawn small to find room between them. It gets the spacing of the other text of its size.
    static func evenlySpaced(_ layout: LayoutModel) -> LayoutModel {
        func usual(_ blocks: [LayoutBlock]) -> Double? {
            let spacings = blocks.filter { $0.translate && $0.lines.count >= 3 }.map { (spacing: $0.linePitch / $0.fontSize, letters: $0.text.count) }.sorted { $0.spacing < $1.spacing }
            var rest = spacings.reduce(0) { $0 + $1.letters } / 2
            return spacings.first { rest -= $0.letters; return rest <= 0 }?.spacing
        }
        let ofSize = Dictionary(grouping: layout.blocks, by: \.fontSize).compactMapValues(usual), ofAll = usual(layout.blocks)
        var out = layout
        for (i, block) in layout.blocks.enumerated() {
            guard let spacing = ofSize[block.fontSize] ?? ofAll, block.linePitch > 1.12 * spacing * block.fontSize else { continue }
            out.blocks[i].linePitch = spacing * block.fontSize
        }
        return out
    }

    // MARK: - Formulas in a line

    static let formulaKey = NSAttributedString.Key("PaperLensFormula")
    /// Holds two signs together at the end of a line, and is no letter of the text.
    static let joiner = "\u{2060}"

    /// A piece of a formula, which stands in the text as one sign.
    final class Formula {
        let piece: FormulaSetter.Piece, size: CGFloat, letters: String
        /// It would run into the words of the next line.
        let isTall: Bool
        let ascent: CGFloat, descent: CGFloat

        init(_ piece: FormulaSetter.Piece, size: CGFloat, letters: String, font: CTFont, pitch: CGFloat, mayBeTall: Bool) {
            self.piece = piece; self.size = size; self.letters = letters
            let height = piece.height * size, depth = piece.depth * size, letter = CTFontGetSize(font)
            isTall = mayBeTall && (height > pitch - 0.1 * letter || depth > pitch - 0.7 * letter)
            // Otherwise no more than the words around it have, or the lines would not stay evenly spaced.
            ascent = isTall ? height : min(height, CTFontGetAscent(font))
            descent = isTall ? depth : min(depth, CTFontGetDescent(font))
        }

        func sign(_ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
            var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateCurrentVersion, dealloc: { Unmanaged<Formula>.fromOpaque($0).release() },
                                                   getAscent: { Unmanaged<Formula>.fromOpaque($0).takeUnretainedValue().ascent },
                                                   getDescent: { Unmanaged<Formula>.fromOpaque($0).takeUnretainedValue().descent },
                                                   getWidth: { let f = Unmanaged<Formula>.fromOpaque($0).takeUnretainedValue(); return f.piece.width * f.size })
            var attributes = attributes
            attributes[formulaKey] = self
            attributes[kCTRunDelegateAttributeName as NSAttributedString.Key] = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(self).toOpaque())
            return NSAttributedString(string: "\u{FFFC}", attributes: attributes)
        }
    }

    /// The formula in type; nil when it has to be written as text. `letters`: how it is written as text, which is what is selected in it.
    /// `room`: how wide a line may be, and how tall.
    static func formula(_ latex: String, as letters: String, font: CTFont, pitch: CGFloat, room: CGSize) -> [Formula]? {
        guard let pieces = FormulaSetter.shared.pieces(of: latex), let widest = pieces.map(\.width).max(), let tallest = pieces.map({ $0.height + $0.depth }).max() else { return nil }
        // As large as in the original: the words are drawn a little smaller there (`initialScale`).
        var size = CTFontGetSize(font) * 1.05
        if widest * size > room.width {
            guard room.width > widest * size * 0.6 else { return nil }
            size = room.width / widest
        }
        let mayBeTall = tallest * size < room.height
        if !mayBeTall, tallest * size > 1.5 * pitch { size = 1.5 * pitch / tallest }

        let all = Array(letters), total = pieces.reduce(0) { $0 + $1.width }
        var x: CGFloat = 0, start = 0
        return pieces.map { piece in
            x += piece.width
            let end = total > 0 ? max(start, min(all.count, Int((CGFloat(all.count) * x / total).rounded()))) : all.count
            defer { start = end }
            return Formula(piece, size: size, letters: String(all[start..<end]), font: font, pitch: pitch, mayBeTall: mayBeTall)
        }
    }

    /// Where the formulas of a frame stand on the page.
    static func formulas(in f: PlacedFrame) -> [(Formula, CGPoint)] {
        let lines = CTFrameGetLines(f.frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(f.frame, CFRange(location: 0, length: 0), &origins)
        return zip(lines, origins).flatMap { line, origin in
            (CTLineGetGlyphRuns(line) as! [CTRun]).compactMap { run in
                guard let formula = (CTRunGetAttributes(run) as NSDictionary)[formulaKey.rawValue] as? Formula else { return nil }
                var place = CGPoint.zero
                CTRunGetPositions(run, CFRange(location: 0, length: 1), &place)
                return (formula, CGPoint(x: f.rect.minX + origin.x + place.x, y: f.rect.minY + origin.y))
            }
        }
    }

    /// Rectangles of each translated sentence inside the frames (line origins are relative to the frame rect).
    static func targetRects(frames: [PlacedFrame], text: UnitText, unit: LayoutUnit, translated t: TranslatedParagraph) -> [LayoutRenderIndex.Target] {
        var rectsByIndex: [Int: [PageRect]] = [:], linesByIndex: [Int: [LayoutRenderIndex.Line]] = [:]
        let string = text.attributed.string as NSString
        for f in frames {
            let lines = CTFrameGetLines(f.frame) as! [CTLine]
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(f.frame, CFRange(location: 0, length: 0), &origins)
            for (i, line) in lines.enumerated() {
                let lr = CTLineGetStringRange(line)
                let lineRange = NSRange(location: lr.location, length: lr.length)
                var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
                _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
                let origin = CGPoint(x: f.rect.minX + origins[i].x, y: f.rect.minY + origins[i].y)
                for (k, sr) in text.sentenceRanges {
                    let inter = NSIntersectionRange(lineRange, sr)
                    guard inter.length > 0 else { continue }
                    let x0 = CTLineGetOffsetForStringIndex(line, inter.location, nil)
                    let x1 = CTLineGetOffsetForStringIndex(line, inter.location + inter.length, nil)
                    guard x1 - x0 > 0.5 else { continue }
                    let rect = CGRect(x: origin.x + x0, y: origin.y - descent, width: x1 - x0, height: ascent + descent)
                    rectsByIndex[k, default: []].append(PageRect(page: f.page, rect: rect))
                    // Where every character begins, for memos on single words. A formula is one sign of the line, but has letters to select.
                    var words = "", offset = inter.location, xs: [Double] = []
                    for c in string.substring(with: inter) {
                        let letters = (text.attributed.attribute(formulaKey, at: offset, effectiveRange: nil) as? Formula)?.letters ?? (c == Character(joiner) ? "" : String(c))
                        let from = CTLineGetOffsetForStringIndex(line, offset, nil)
                        offset += String(c).utf16.count
                        let step = (CTLineGetOffsetForStringIndex(line, offset, nil) - from) / CGFloat(max(1, letters.count))
                        xs += letters.indices.enumerated().map { Double(origin.x + from + CGFloat($0.offset) * step) }
                        words += letters
                    }
                    xs.append(Double(rect.maxX))
                    linesByIndex[k, default: []].append(LayoutRenderIndex.Line(text: words, x: xs.map { ($0 * 10).rounded() / 10 }))
                }
            }
        }
        return t.sentences.indices.compactMap { k in
            guard let rects = rectsByIndex[k] else { return nil }
            return LayoutRenderIndex.Target(paragraphID: unit.paragraphID, index: k, src: t.sentences[k].src, rects: rects, lines: linesByIndex[k])
        }
    }

    // MARK: - Source rectangles (original PDF)

    /// `starts`: where the lines of each page begin in its text.
    static func sourceRects(paragraph: Paragraph, blocks: [LayoutBlock], pdf: PDFDocument, pageStrings: [NSString], starts: [Int: [Int]]) -> [LayoutRenderIndex.Source] {
        // Concatenate the page-string spans of the unit's blocks, remembering where each piece came from.
        struct Segment { var page: Int; var pageOffset: Int; var start: Int; var length: Int }
        var combined = ""
        var segments: [Segment] = []
        for block in blocks where block.page < pageStrings.count {
            let pageStr = pageStrings[block.page], own = Set(block.lines.map(\.location)), others = (starts[block.page] ?? []).filter { !own.contains($0) }
            // The lines of a paragraph follow each other in the text of the page, unless they were put in order (`inReadingOrder`).
            var spans: [Range<Int>] = []
            for line in block.lines where line.location >= 0 {
                let end = min(pageStr.length, line.location + line.length)
                guard end > line.location else { continue }
                if let span = spans.last, line.location >= span.upperBound, !others.contains(where: { $0 >= span.upperBound && $0 < line.location }) { spans[spans.count - 1] = span.lowerBound..<end } else { spans.append(line.location..<end) }
            }
            for span in spans {
                segments.append(Segment(page: block.page, pageOffset: span.lowerBound, start: combined.utf16.count, length: span.count))
                combined += pageStr.substring(with: NSRange(location: span.lowerBound, length: span.count)) + "\n"
            }
        }
        let unitRects = blocks.map(\.pageRect)
        guard !segments.isEmpty else {
            return paragraph.sentences.map { LayoutRenderIndex.Source(id: $0.id, paragraphID: paragraph.id, rects: unitRects, approximate: true) }
        }
        let normalized = NormalizedText(combined)

        var hits: [(sentence: Sentence, range: NSRange?, partial: Bool)] = []
        var cursor = 0
        for s in paragraph.sentences {
            let query = TextNormalizer.collapseWhitespace(s.text.replacingOccurrences(of: "⟦m\\d+⟧", with: " ", options: .regularExpression))
            var found: NSRange? = nil
            var partial = false
            for (i, attempt) in PDFTextLocator.attempts(for: query).enumerated() {
                if let r = normalized.find(attempt, after: cursor) ?? normalized.find(attempt) {
                    found = r; partial = i > 0; break
                }
            }
            if let found { cursor = found.location + (partial ? 0 : found.length) }
            hits.append((s, found, partial))
        }
        if let places = normalized.places(of: paragraph.sentences) { hits = zip(paragraph.sentences, places).map { ($0, $1, false) } }
        // A partial hit (prefix window) extends to the next sentence's start.
        for i in hits.indices where hits[i].partial {
            guard let r = hits[i].range else { continue }
            let nextStart = hits.dropFirst(i + 1).compactMap { $0.range?.location }.first { $0 > r.location } ?? (combined.utf16.count)
            hits[i].range = NSRange(location: r.location, length: max(r.length, nextStart - r.location))
        }

        var out: [LayoutRenderIndex.Source] = []
        for hit in hits {
            guard let r = hit.range else {
                out.append(LayoutRenderIndex.Source(id: hit.sentence.id, paragraphID: paragraph.id, rects: unitRects, approximate: true))
                continue
            }
            var rects: [PageRect] = []
            for seg in segments {
                let segRange = NSRange(location: seg.start, length: seg.length)
                let inter = NSIntersectionRange(segRange, r)
                guard inter.length > 0, let page = pdf.page(at: seg.page) else { continue }
                let pageRange = NSRange(location: seg.pageOffset + (inter.location - seg.start), length: inter.length)
                guard let sel = page.selection(for: pageRange) else { continue }
                for line in sel.selectionsByLine() {
                    let b = line.bounds(for: page)
                    if b.width > 0.5, b.height > 0.5 { rects.append(PageRect(page: seg.page, rect: b)) }
                }
            }
            if rects.isEmpty {
                out.append(LayoutRenderIndex.Source(id: hit.sentence.id, paragraphID: paragraph.id, rects: unitRects, approximate: true))
            } else {
                out.append(LayoutRenderIndex.Source(id: hit.sentence.id, paragraphID: paragraph.id, rects: rects, approximate: false))
            }
        }
        return out
    }

    // MARK: - Background colour under a block

    /// Samples the rendered page just outside a block so shaded boxes keep their colour.
    final class BackgroundSampler {
        private let document: PDFDocument
        private var bitmaps: [Int: NSBitmapImageRep] = [:]
        private let scale: CGFloat = 0.5

        init(document: PDFDocument) { self.document = document }

        private func bitmap(for index: Int, page: PDFPage) -> NSBitmapImageRep? {
            if let b = bitmaps[index] { return b }
            let box = page.bounds(for: .mediaBox)
            let size = CGSize(width: max(1, box.width * scale), height: max(1, box.height * scale))
            let image = page.thumbnail(of: size, for: .mediaBox)
            guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
            bitmaps[index] = rep
            return rep
        }

        func color(for block: LayoutBlock, page: PDFPage) -> CGColor {
            guard let rep = bitmap(for: block.page, page: page) else { return .white }
            let box = page.bounds(for: .mediaBox)
            let r = block.rect
            let probes = [CGPoint(x: r.minX - 3, y: r.midY), CGPoint(x: r.maxX + 3, y: r.midY),
                          CGPoint(x: r.midX, y: r.maxY + 2), CGPoint(x: r.midX, y: r.minY - 2)]
            var colors: [(CGFloat, CGFloat, CGFloat)] = []
            for p in probes {
                let px = Int((p.x - box.minX) / box.width * CGFloat(rep.pixelsWide))
                let py = Int((box.maxY - p.y) / box.height * CGFloat(rep.pixelsHigh))
                guard px >= 0, py >= 0, px < rep.pixelsWide, py < rep.pixelsHigh, let c = rep.colorAt(x: px, y: py) else { continue }
                colors.append((c.redComponent, c.greenComponent, c.blueComponent))
            }
            guard colors.count >= 3 else { return .white }
            let avg = colors.reduce((0, 0, 0)) { ($0.0 + $1.0, $0.1 + $1.1, $0.2 + $1.2) }
            let n = CGFloat(colors.count)
            let mean = (avg.0 / n, avg.1 / n, avg.2 / n)
            let spread = colors.map { abs($0.0 - mean.0) + abs($0.1 - mean.1) + abs($0.2 - mean.2) }.max() ?? 0
            // Uniform and not white: keep it. Otherwise (text, lines, gradients) paint white.
            if spread < 0.08, mean.0 + mean.1 + mean.2 < 2.94, mean.0 + mean.1 + mean.2 > 1.2 {
                return CGColor(red: mean.0, green: mean.1, blue: mean.2, alpha: 1)
            }
            return .white
        }
    }
}

extension NormalizedText {
    /// Where the sentences of a paragraph with repaired formulas stand. The text of the PDF has the loose letters of the formulas between their
    /// words, so all the words of the paragraph are laid beside those of the PDF, in order. nil for a paragraph without formulas.
    func places(of sentences: [Sentence]) -> [NSRange?]? {
        guard sentences.contains(where: { $0.text.contains(MathPlaceholder.open) }) else { return nil }
        var words: [(text: String, from: Int, to: Int)] = [], start = 0
        let units = Array(normalized.utf16)
        for i in 0...units.count where i == units.count || units[i] == 0x20 {
            if i > start { words.append((String(utf16CodeUnits: Array(units[start..<i]), count: i - start), start, i)) }
            start = i + 1
        }
        // A formula is a word of its own that is found nowhere.
        let own = sentences.map { s in
            s.text.replacingOccurrences(of: "⟦m\\d+⟧", with: " ⟦ ", options: .regularExpression).split(separator: "⟦", omittingEmptySubsequences: false)
                .map { Self.normalizeQuery(String($0)).split(separator: " ").map(String.init) }.joined(separator: ["⟦"]).map { $0 }
        }
        let all = own.flatMap { $0 }
        var partner = [Int?](repeating: nil, count: all.count), removed = Set<Int>(), inserted = Set<Int>()
        for change in all.difference(from: words.map(\.text)) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }
        var k = 0
        for i in all.indices where !inserted.contains(i) {
            while removed.contains(k) { k += 1 }
            partner[i] = k
            k += 1
        }
        var found: [(first: Int, last: Int)?] = [], next = 0
        for sentence in own {
            let here = partner[next..<(next + sentence.count)].compactMap { $0 }
            found.append(here.first.map { ($0, here.last!) })
            next += sentence.count
        }
        // The letters between two sentences belong to the one that has a formula there. If both have, the first one goes on to its full stop.
        for i in found.indices.dropLast() {
            guard let a = found[i], let b = found[i + 1], b.first > a.last + 1 else { continue }
            var end = a.last
            if own[i].suffix(2).contains("⟦") {
                let stop = own[i + 1].prefix(2).contains("⟦") ? (a.last + 1..<b.first).first { words[$0].text.last == own[i].last?.last } : nil
                end = stop ?? b.first - 1
            }
            found[i]!.last = end
            found[i + 1]!.first = end + 1
        }
        if let first = found.first, first != nil { found[0]!.first = 0 }
        if let last = found.last, last != nil { found[found.count - 1]!.last = words.count - 1 }
        return found.map { place in
            place.map { NSRange(location: map[words[$0.first].from], length: map[words[$0.last].to - 1] + 1 - map[words[$0.first].from]) }
        }
    }

    /// Like `find`, but only matches that start at or after the given ORIGINAL offset.
    public func find(_ query: String, after originalOffset: Int) -> NSRange? {
        let q = Self.normalizeQuery(query)
        guard !q.isEmpty else { return nil }
        // First normalized index whose original offset is >= originalOffset.
        var lo = 0, hi = map.count
        while lo < hi { let mid = (lo + hi) / 2; if map[mid] < originalOffset { lo = mid + 1 } else { hi = mid } }
        guard lo < map.count else { return nil }
        let startIndex = normalized.utf16.index(normalized.utf16.startIndex, offsetBy: lo)
        guard let r = normalized.range(of: q, range: startIndex..<normalized.endIndex) else { return nil }
        let ns = NSRange(r, in: normalized)
        guard ns.location < map.count else { return nil }
        let start = map[ns.location]
        let lastIndex = min(map.count - 1, ns.location + ns.length - 1)
        return NSRange(location: start, length: max(1, map[lastIndex] + 1 - start))
    }
}
