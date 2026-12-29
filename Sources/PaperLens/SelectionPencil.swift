import AppKit
import PDFKit

/// A pencil line under the words that are being selected in a PDF, in place of the block of colour PDFKit draws.
/// The same line as `pencil` in Reader/marks.js. Words that were searched for keep their colour (PDFFindState).
@MainActor
final class SelectionPencil {
    private weak var view: PDFView?
    private var lines: [PencilLine] = []
    private var places: [(page: PDFPage, rect: CGRect)] = []
    private var watchers: [NSObjectProtocol] = []
    /// The words of a drag, when they are known better than PDFKit knows them: a translated PDF still has the letters
    /// of the original under its paper, and PDFKit selects them, too.
    var words: (() -> [(page: PDFPage, rect: CGRect)]?)?
    /// Lines were drawn or taken away.
    var changedLines: ((Bool) -> Void)?
    var active: Bool { !places.isEmpty }
    /// A longer selection keeps the colour of the system.
    private static let most = 400

    init(_ view: PDFView) {
        self.view = view
        func on(_ name: Notification.Name, _ object: AnyObject?, _ act: @escaping @MainActor (SelectionPencil) -> Void) {
            watchers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            })
        }
        on(.PDFViewSelectionChanged, view) { $0.changed() }
        on(.PDFViewScaleChanged, view) { $0.place() }
        on(.PDFViewDocumentChanged, view) { $0.changed() }
    }

    deinit { watchers.forEach(NotificationCenter.default.removeObserver) }

    /// Takes the system's colour off a selection before it is drawn.
    static func bare(_ selection: PDFSelection?) {
        guard let selection, selection.color == nil else { return }
        selection.color = .clear
    }

    private func changed() {
        places = []
        if let view, let selection = view.currentSelection, selection.color == nil || selection.color?.alphaComponent == 0 {
            if let own = words?() { places = own } else { for line in selection.selectionsByLine() {
                for page in line.pages where !(line.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                    let r = line.bounds(for: page)
                    if r.width > 0.5, r.height > 0.5 { places.append((page, r)) }
                }
                if places.count > Self.most { places = []; break }
            } }
            selection.color = places.isEmpty ? nil : .clear
        }
        place()
        changedLines?(active)
    }

    /// Puts the lines where their words are now: another zoom moves them.
    func place() {
        guard let view, let sheet = view.documentView else { return }
        while lines.count > places.count { lines.removeLast().removeFromSuperview() }
        for (i, p) in places.enumerated() {
            let r = sheet.convert(view.convert(p.rect, from: p.page), from: view)
            // Small letters get a finer line, as in marks.js.
            let size = max(0.55, min(1.2, r.height / 18)), foot = sheet.isFlipped ? r.maxY + 0.6 * size : r.minY - 0.6 * size
            if i == lines.count { lines.append(PencilLine()) }
            lines[i].size = size
            lines[i].put(CGRect(x: r.minX - 2, y: foot - PencilLine.height / 2, width: r.width + 4, height: PencilLine.height), in: sheet)
        }
    }
}

/// A PDF view with a pencil line under what is selected.
class PencilPDFView: PDFView {
    private(set) lazy var pencil = SelectionPencil(self)

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { _ = pencil }
    }

    override func setCurrentSelection(_ selection: PDFSelection?, animate: Bool) {
        SelectionPencil.bare(selection)
        super.setCurrentSelection(selection, animate: animate)
    }
}

/// One stroke, as wide as this view. The page under it is white in dark mode, too.
private final class PencilLine: NSView {
    static let height: CGFloat = 8
    var size: CGFloat = 1

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.zPosition = 10
        // Never over a letter that reaches down to it.
        layer?.compositingFilter = "multiplyBlendMode"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func put(_ frame: CGRect, in sheet: NSView) {
        if superview !== sheet { sheet.addSubview(self) }
        guard frame != self.frame else { return }
        self.frame = frame
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let x = frame.minX, seed = Double(frame.minY.rounded())
        if let grain = Self.grain { context.clip(to: CGRect(x: -x.truncatingRemainder(dividingBy: 97), y: 0, width: 4096, height: 16), mask: grain) }
        context.setFillColor(NSColor.hex(0x5878a8).cgColor)
        context.addPath(Self.stroke(from: x, to: frame.maxX, y: bounds.midY, seed: seed, width: 2.5 * size, bend: 0.5 * size, origin: x))
        context.fillPath()
        guard frame.width > 28 else { return }
        context.setAlpha(0.55)
        context.addPath(Self.stroke(from: x + 7, to: frame.maxX - 8, y: bounds.midY + 0.9 * size, seed: seed * 2, width: 1.5 * size, bend: 0.6 * size, origin: x))
        context.fillPath()
    }

    private static func chance(_ seed: Double) -> Double {
        let x = sin(seed * 127.1 + 11.7) * 43758.5453
        return x - x.rounded(.down)
    }

    /// `stroke` in marks.js: its shape hangs on the place on the page, so a line that is being drawn only grows.
    private static func stroke(from x0: CGFloat, to x1: CGFloat, y: CGFloat, seed: Double, width: Double, bend: Double, origin: CGFloat) -> CGPath {
        var xs = [Double(x0)], k = ((Double(x0) + 3) / 14).rounded(.up)
        while k * 14 < Double(x1) - 3 { xs.append(k * 14); k += 1 }
        xs.append(Double(x1))
        var up: [CGPoint] = [], down: [CGPoint] = []
        for x in xs {
            let wave = sin(x / (70 + 60 * chance(seed)) + 6 * chance(seed + 5)) * bend
            let edge = max(0, min(1, (x - Double(x0) + 1) / 9, (Double(x1) - x + 1) / 12))
            let half = width * (0.72 + 0.28 * chance(seed + (x / 14).rounded() * 1.7)) * (0.35 + 0.65 * edge) / 2
            up.append(CGPoint(x: x - Double(origin), y: Double(y) + wave - half))
            down.insert(CGPoint(x: x - Double(origin), y: Double(y) + wave + half), at: 0)
        }
        let path = CGMutablePath()
        func along(_ p: [CGPoint]) {
            for i in 1..<p.count { path.addQuadCurve(to: CGPoint(x: (p[i - 1].x + p[i].x) / 2, y: (p[i - 1].y + p[i].y) / 2), control: p[i - 1]) }
            path.addLine(to: p[p.count - 1])
        }
        path.move(to: up[0]); along(up)
        path.addLine(to: down[0]); along(down)
        path.closeSubpath()
        return path
    }

    /// The grain of paper: how much of the graphite stays on it, two dots to a point.
    private static let grain: CGImage? = {
        let w = 8192, h = 32
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Double { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Double(state % 65536) / 65536 }
        // Two layers of noise, one twice as fine, as feTurbulence makes them.
        func layer(_ cell: Double) -> [Double] {
            let cw = Int(Double(w) / cell) + 2, ch = Int(Double(h) / cell) + 2
            let dots = (0..<cw * ch).map { _ in next() }
            return (0..<w * h).map { i in
                let x = Double(i % w) / cell, y = Double(i / w) / cell, xi = Int(x), yi = Int(y), fx = x - Double(xi), fy = y - Double(yi)
                let a = dots[yi * cw + xi], b = dots[yi * cw + xi + 1], c = dots[(yi + 1) * cw + xi], d = dots[(yi + 1) * cw + xi + 1]
                return (a + (b - a) * fx) * (1 - fy) + (c + (d - c) * fx) * fy
            }
        }
        let rough = layer(2.1), fine = layer(1.05)
        // The mask is a gray image: white lets the graphite through.
        let bytes = zip(rough, fine).map { UInt8(max(0, min(1, 2.35 - 3.1 * (0.5 + 0.55 * ($0 - 0.5) + 0.3 * ($1 - 0.5)))) * 255) }
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()
}
