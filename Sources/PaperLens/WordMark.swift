import AppKit
import PDFKit
import PaperLensCore
import SwiftUI

/// Colour behind words on a page of a PDF: a highlighter for memos and questions (`MarkBand`), an even ground for a
/// sentence. A stamp, because PDFKit draws a highlight itself and never asks `draw`.
/// It lies over the page and cannot be multiplied into it, so the colour is as thin as it can be: letters stay dark.
/// The page is white in dark mode, too, so there is one set of colours, the light ones of reader.css.
final class WordMark: PDFAnnotation {
    enum Look {
        case memo, ask
        /// The memo that is open: a second, thinner coat over its `memo` coat. Two full ones make the letters brown.
        case memoOpen, askOpen
        /// The sentence under the pointer, or the one that was clicked.
        case hover, chosen
        /// A dotted line: the words of this memo are not there any more.
        case lost

        var color: NSColor {
            switch self {
            case .memo: return .hex(0xffdcc4)
            case .memoOpen: return .hex(0xffe8d9)
            case .ask: return .hex(0xe4dcf7)
            case .askOpen: return .hex(0xede7fa)
            case .hover: return .hex(0xe3e9fc)
            case .chosen: return .hex(0xd3ddfb)
            case .lost: return .hex(0xe07b39)
            }
        }

        /// The thinnest coat that gives this colour on white paper.
        var coat: CGColor {
            let c = [color.redComponent, color.greenComponent, color.blueComponent], alpha = 1 - (c.min() ?? 0)
            guard alpha > 0 else { return .white }
            let thin = c.map { ($0 - 1 + alpha) / alpha }
            return CGColor(srgbRed: thin[0], green: thin[1], blue: thin[2], alpha: alpha)
        }
    }

    let look: Look
    let words: CGRect
    /// A stretch of highlighter instead of an even ground.
    let band: MarkBand?

    init(_ words: CGRect, _ look: Look, band: MarkBand? = nil) {
        self.look = look
        self.words = words
        self.band = band
        super.init(bounds: words.insetBy(dx: -3, dy: -2), forType: .stamp, withProperties: nil)
        color = look.color
    }

    convenience init(_ band: MarkBand, _ look: Look) { self.init(band.rect, look, band: band) }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        if look == .lost {
            context.setStrokeColor(look.color.cgColor)
            context.setLineWidth(0.9)
            context.setLineCap(.round)
            context.setLineDash(phase: 0, lengths: [0.1, 2.2])
            context.move(to: CGPoint(x: words.minX, y: words.minY - 0.6))
            context.addLine(to: CGPoint(x: words.maxX, y: words.minY - 0.6))
            context.strokePath()
            return
        }
        context.setFillColor(look.coat)
        if let band {
            // Slightly slanted ends, a little outside the words.
            var r = words.insetBy(dx: 0, dy: -0.4)
            if band.part != .whole { r = CGRect(x: r.minX, y: band.part == .upper ? r.midY : r.minY, width: r.width, height: r.height / 2) }
            let left = r.minX - (band.start ? 1.5 : 0), right = r.maxX + (band.end ? 1.5 : 0)
            let lean = min(r.height * 0.13, r.width / 3), a = band.start ? lean : 0, z = band.end ? lean : 0
            context.addLines(between: [CGPoint(x: left + a, y: r.maxY), CGPoint(x: right, y: r.maxY), CGPoint(x: right - z, y: r.minY), CGPoint(x: left, y: r.minY)])
            context.closePath()
            context.fillPath()
            return
        }
        let r = words.insetBy(dx: -1.2, dy: -0.4), corner = min(2.4, r.height / 3)
        context.addPath(CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.fillPath()
    }
}

/// The soft edge between two pages side by side: the translation lies on the left like a sheet over the original.
/// The same edge as `.pl-sheet` in reader.css.
struct SheetEdge: View {
    var body: some View {
        LinearGradient(colors: [Color(nsColor: PL.edgeNS), .clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: 24)
            .allowsHitTesting(false)
    }
}

final class SheetEdgeView: NSView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSGradient(starting: PL.edgeNS, ending: PL.edgeNS.withAlphaComponent(0))?.draw(in: bounds, angle: 0)
    }
}
