import AppKit
import PDFKit
import PaperLensCore

// Stamps, because PDFKit draws a highlight itself and never asks `draw`.

/// The line "여기까지 읽음" on a page of a PDF, with its words in the margin; dashed while it only shows where
/// a click would put it.
final class ReadingLine: PDFAnnotation {
    private let end: LayoutEnds.End
    private let when: String?
    private let words: [CTLine]
    private let size: CGFloat

    init(_ end: LayoutEnds.End, when: String?) {
        self.end = end
        self.when = when
        let color = PL.readNS.resolved(dark: false)   // the page of a PDF is white in dark mode, too
        func line(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]))
        }
        func make(_ size: CGFloat) -> [CTLine] {
            [line(L("Read up to Here"), size, .semibold, color)] + (when.map { [line($0, size * 0.86, .regular, NSColor(white: 0.42, alpha: 1))] } ?? [])
        }
        let room = max(12, end.margin - 12), wide = make(9).map(Self.width).max() ?? 1
        size = max(4, min(9, 9 * room / wide))
        words = make(size)
        let text = words.map(Self.width).max() ?? 0
        let left = end.wordsAtLeft ? end.left - 7 - text : end.left, right = end.wordsAtLeft ? end.right : end.right + 7 + text
        super.init(bounds: CGRect(x: left - 2, y: end.y - size * 1.7, width: right - left + 4, height: size * 3.2), forType: .stamp, withProperties: nil)
        color.usingColorSpace(.deviceRGB).map { self.color = $0 }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func width(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(when == nil ? 0.8 : 1)
        context.setStrokeColor(PL.readNS.resolved(dark: false).cgColor)
        context.setLineWidth(when == nil ? 0.7 : 1)
        if when == nil { context.setLineDash(phase: 0, lengths: [3, 2.5]) }
        context.move(to: CGPoint(x: end.left - 3, y: end.y))
        context.addLine(to: CGPoint(x: end.right + 3, y: end.y))
        context.strokePath()
        context.textMatrix = .identity
        // One row stands on the height of the line, two rows around it.
        var y = words.count == 1 ? end.y - size * 0.34 : end.y + size * 0.2
        for line in words {
            context.textPosition = CGPoint(x: end.wordsAtLeft ? end.left - 7 - Self.width(line) : end.right + 7, y: y)
            CTLineDraw(line, context)
            y -= size * 1.2
        }
    }
}

/// Makes what was read fainter: a thin coat of the paper's white.
final class ReadVeil: PDFAnnotation {
    private let path: CGPath

    init(_ rects: [CGRect], page: CGRect) {
        // One shape, so that blocks lying over each other are not covered twice.
        let path = CGMutablePath()
        rects.forEach { path.addRect($0.insetBy(dx: -1.5, dy: -1)) }
        self.path = path
        super.init(bounds: path.boundingBox.intersection(page), forType: .stamp, withProperties: nil)
        color = .white
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        context.setFillColor(CGColor(gray: 1, alpha: 0.38))
        context.addPath(path)
        context.fillPath(using: .winding)
        context.restoreGState()
    }
}
