import CoreText
import Foundation
import JavaScriptCore

/// Formulas in type for the translated PDF. KaTeX, which the reader shows them with, works out where every sign stands; here its
/// boxes are read the way katex.css has them, and the signs are drawn with its fonts. No web page is needed for it.
final class FormulaSetter: @unchecked Sendable {
    static let shared = FormulaSetter()

    /// A part of a formula that stays on one line (a line may end between two of them). All lengths are in font sizes.
    struct Piece {
        var width: CGFloat = 0, height: CGFloat = 0, depth: CGFloat = 0
        var marks: [Mark] = []

        fileprivate mutating func add(_ other: Piece, x: CGFloat = 0, y: CGFloat = 0) {
            marks += other.marks.map { $0.moved(x, y) }
        }
    }

    enum Mark {
        case sign(String, font: String, size: CGFloat, at: CGPoint)
        case shape(CGPath)

        fileprivate func moved(_ x: CGFloat, _ y: CGFloat) -> Mark {
            guard x != 0 || y != 0 else { return self }
            switch self {
            case .sign(let text, let font, let size, let p): return .sign(text, font: font, size: size, at: CGPoint(x: p.x + x, y: p.y + y))
            case .shape(let path):
                var move = CGAffineTransform(translationX: x, y: y)
                return .shape(path.copy(using: &move) ?? path)
            }
        }
    }

    private struct Unknown: Error {}

    private let lock = NSLock()
    private var known: [String: [Piece]?] = [:]
    private var fonts: [String: CTFontDescriptor?] = [:]
    private lazy var boxes: JSValue? = {
        guard let folder = try? ReaderBundle.resourceURL().appendingPathComponent("katex"), let context = JSContext(),
              let source = try? String(contentsOf: folder.appendingPathComponent("katex.min.js"), encoding: .utf8) else { return nil }
        context.evaluateScript(source)
        return context.evaluateScript(Self.script)
    }()

    /// The formula in pieces, or nil when KaTeX does not know what is written in it.
    func pieces(of latex: String) -> [Piece]? {
        lock.lock(); defer { lock.unlock() }
        if let found = known[latex] { return found }
        var made: [Piece]?
        if let text = boxes?.call(withArguments: [latex])?.toString(), let root = try? JSONDecoder().decode(Box.self, from: Data(text.utf8)) {
            made = try? (root.children ?? []).map { base in
                guard base.classes?.contains("base") == true else { throw Unknown() }
                var piece = try set(base, Look(), across: 0)
                piece.height = base.height ?? 0
                piece.depth = base.depth ?? 0
                return piece
            }
        }
        if made?.isEmpty == true { made = nil }
        known[latex] = .some(made)
        return made
    }

    /// Draws a piece with its left end on the line of writing at `origin`.
    func draw(_ piece: Piece, at origin: CGPoint, size: CGFloat, in ctx: CGContext) {
        lock.lock(); defer { lock.unlock() }
        ctx.textMatrix = .identity
        for mark in piece.marks {
            switch mark {
            case .sign(let text, let name, let scale, let p):
                guard let descriptor = descriptor(name) else { continue }
                let font = CTFontCreateWithFontDescriptor(descriptor, size * scale, nil)
                var x = origin.x + p.x * size
                let places = (advances(text, name) ?? []).map { width in
                    defer { x += width * scale * size }
                    return CGPoint(x: x, y: origin.y + p.y * size)
                }
                CTFontDrawGlyphs(font, Self.glyphs(text, font), places, places.count, ctx)
            case .shape(let path):
                var place = CGAffineTransform(a: size, b: 0, c: 0, d: size, tx: origin.x, ty: origin.y)
                guard let path = path.copy(using: &place) else { continue }
                ctx.addPath(path)
                ctx.fillPath()
            }
        }
    }

    // MARK: - KaTeX's boxes

    private static let script = """
    (function (latex) {
      function plain(n) {
        if (n instanceof katex.__domTree.SymbolNode) return { text: n.text, italic: n.italic, classes: n.classes, style: n.style };
        if (n instanceof katex.__domTree.SvgNode) return { view: n.attributes, paths: n.children.map(function (p) { return / d=["']([^"']*)/.exec(p.toMarkup())[1]; }) };
        return { classes: n.classes, style: n.style, height: n.height, depth: n.depth, children: n.children.map(plain) };
      }
      return JSON.stringify(plain(katex.__renderToHTMLTree(latex, { throwOnError: true, strict: "ignore" }).children[0]));
    })
    """

    private struct Box: Decodable {
        var classes: [String]?
        var style: [String: String]?
        var height: CGFloat?, depth: CGFloat?
        var children: [Box]?
        /// A sign, or several of the same kind. `italic`: how far the last one leans out of its width.
        var text: String?, italic: CGFloat?
        /// A drawing: the attributes of its <svg>.
        var view: [String: String]?, paths: [String]?

        func has(_ name: String) -> Bool { classes?.contains(name) == true }

        func length(_ name: String) -> CGFloat? {
            guard let value = style?[name], value.hasSuffix("em") else { return nil }
            return Double(value.dropLast(2)).map { CGFloat($0) }
        }
    }

    /// What a box hands down to the boxes in it.
    private struct Look {
        var family = "Main", isBold = false, isItalic = false, isHidden = false
        var size: CGFloat = 1
        /// Where a narrow box stands in a pile: 0 left, 0.5 middle, 1 right.
        var side: CGFloat = 0

        var font: String {
            switch family {
            case "Main": return "Main-" + (isBold ? (isItalic ? "BoldItalic" : "Bold") : (isItalic ? "Italic" : "Regular"))
            case "Math": return isBold ? "Math-BoldItalic" : "Math-Italic"
            case "SansSerif": return isBold ? "SansSerif-Bold" : (isItalic ? "SansSerif-Italic" : "SansSerif-Regular")
            case "Caligraphic", "Fraktur": return family + (isBold ? "-Bold" : "-Regular")
            default: return family + "-Regular"
            }
        }

        static let sizes: [CGFloat] = [0.5, 0.6, 0.7, 0.8, 0.9, 1, 1.2, 1.44, 1.728, 2.074, 2.488]

        mutating func take(_ classes: [String]) {
            for name in classes {
                switch name {
                case "textbf": isBold = true
                case "textit": isItalic = true
                case "textrm": family = "Main"
                case "textsf", "mathsf": family = "SansSerif"
                case "texttt", "mathtt": family = "Typewriter"
                case "mathnormal": family = "Math"; isItalic = true
                case "mathit": family = "Main"; isItalic = true
                case "mathrm": isItalic = false
                case "mainrm": family = "Main"; isItalic = false
                case "mathbf": family = "Main"; isBold = true
                case "boldsymbol": family = "Math"; isBold = true; isItalic = true
                case "amsrm", "mathbb", "textbb": family = "AMS"
                case "mathcal": family = "Caligraphic"
                case "mathfrak", "textfrak": family = "Fraktur"
                case "mathboldfrak", "textboldfrak": family = "Fraktur"; isBold = true
                case "mathscr", "textscr": family = "Script"
                case "mathboldsf", "textboldsf": family = "SansSerif"; isBold = true
                case "mathitsf", "mathsfit", "textitsf": family = "SansSerif"; isItalic = true
                case "small-op", "delim-size1": family = "Size1"
                case "large-op": family = "Size2"
                case "delim-size4": family = "Size4"
                case "mfrac", "accent", "op-limits", "col-align-c", "mover", "munder", "x-arrow": side = 0.5
                case "msupsub", "svg-align", "col-align-l": side = 0
                case "col-align-r": side = 1
                default: break
                }
            }
            if classes.contains("delimsizing"), let n = (1...4).first(where: { classes.contains("size\($0)") }) { family = "Size\(n)" }
            if classes.contains("sizing"), let from = (1...11).first(where: { classes.contains("reset-size\($0)") }), let to = (1...11).first(where: { classes.contains("size\($0)") }) {
                size *= Self.sizes[to - 1] / Self.sizes[from - 1]
            }
        }
    }

    /// Frames, struck-out terms and arrows of diagrams. A formula with one of them is written as text.
    private static let unknown: Set<String> = ["fbox", "fcolorbox", "angl", "sout", "cancel-pad", "cd-vert-arrow", "cd-label-left", "cd-label-right", "eqn-num", "tag", "newline"]

    private static let parts: [String: (from: CGFloat, share: CGFloat)] = [
        "halfarrow-left": (0, 0.502), "halfarrow-right": (0.498, 0.502), "brace-left": (0, 0.251), "brace-center": (0.25, 0.5), "brace-right": (0.749, 0.251),
    ]

    /// One box, from its left end on the line of writing. `width`: how wide the box around it is, for lines and drawings that fill it.
    private func set(_ box: Box, _ outer: Look, across width: CGFloat) throws -> Piece {
        var look = outer
        look.take(box.classes ?? [])
        if box.style?["color"] == "transparent" { look.isHidden = true }
        let em = look.size
        func length(_ name: String) -> CGFloat { (box.length(name) ?? 0) * em }
        guard !(box.classes ?? []).contains(where: Self.unknown.contains) else { throw Unknown() }

        var piece = Piece(), after = length("marginRight")
        if let text = box.text {
            guard let widths = advances(text, look.font) else { throw Unknown() }
            if !look.isHidden { piece.marks = [.sign(text, font: look.font, size: em, at: .zero)] }
            piece.width = widths.reduce(0, +) * em
            if after == 0 { after = (box.italic ?? 0) * em }
        } else if box.has("vlist-t") {
            piece = try pile(box, look, across: width)
        } else if box.has("nulldelimiter") {
            piece.width = 0.12 * em
        } else if box.has("rule") {
            piece.width = length("borderRightWidth")
            piece.marks = [.shape(CGPath(rect: CGRect(x: 0, y: length("bottom"), width: piece.width, height: length("borderTopWidth")), transform: nil))]
        } else if box.has("vertical-separator") {
            let line = length("borderRightWidth")
            piece.marks = [.shape(CGPath(rect: CGRect(x: -line / 2, y: length("verticalAlign"), width: line, height: length("height")), transform: nil))]
        } else if box.length("borderBottomWidth") != nil {   // the line of a fraction, above or below a term
            piece.width = width
            piece.marks = [.shape(CGPath(rect: CGRect(x: 0, y: 0, width: width, height: length("borderBottomWidth")), transform: nil))]
        } else {
            var x: CGFloat = 0
            for child in box.children ?? [] where !child.has("strut") && !child.has("pstrut") {
                guard child.view != nil else {
                    let part = try set(child, look, across: width)
                    piece.add(part, x: x)
                    x += part.width
                    continue
                }
                // It fills its box. The halves of an arrow and the parts of a brace lie on top of each other, each cut off where the next begins.
                let whole = box.length("width").map { $0 * em } ?? width
                let part = Self.parts.first { box.has($0.key) }?.value
                piece.add(try drawing(child, width: whole * (part?.share ?? 1), height: length("height"), em: em), x: whole * (part?.from ?? 0))
                if part == nil { x = max(x, whole) }
            }
            piece.width = max(x, length("width"), length("minWidth"), box.has("stretchy") ? width : 0)
        }

        // Signs that take no room: a slash through another sign, an accent.
        if box.has("llap") || box.has("rlap") || box.has("clap") {
            let shift = box.has("llap") ? -piece.width : box.has("clap") ? -piece.width / 2 : 0
            piece.marks = piece.marks.map { $0.moved(shift, 0) }
            piece.width = 0
        } else if box.has("thinbox") {
            piece.width = 0
        } else if box.has("accent-body") {
            piece.marks = piece.marks.map { $0.moved(length("left"), 0) }
            if !box.has("accent-full") { piece.width = 0 }
        }
        if box.has("op-symbol") || box.has("delimcenter") || box.has("accent-body") { piece.marks = piece.marks.map { $0.moved(0, -length("top")) } }

        var before = length("marginLeft") + length("paddingLeft")
        if box.has("root") { before += 5 / 18 * em; after -= 10 / 18 * em }   // the 3 of a cube root
        if box.has("x-arrow-pad") { before += 0.5 * em; after += 0.5 * em }
        piece.marks = piece.marks.map { $0.moved(before, 0) }
        piece.width += before + after
        return piece
    }

    /// Boxes above each other: indices, fractions, roots, accents, limits, the columns of a matrix.
    private func pile(_ box: Box, _ look: Look, across width: CGFloat) throws -> Piece {
        let rows = box.children?.first?.children?.first?.children ?? []
        let widths = try rows.map { try set($0, look, across: 0).width }
        var piece = Piece()
        piece.width = widths.max() ?? 0
        for row in rows {
            guard let top = row.length("top"), let strut = row.children?.first(where: { $0.has("pstrut") })?.length("height") else { continue }
            // A wide accent is narrower than what it stands on: calc(100% - 0.1em).
            var room = piece.width, row = row
            if let width = row.style?["width"], width.hasPrefix("calc(100% - "), let less = Double(width.dropFirst(12).prefix { $0 != "e" }) {
                room -= CGFloat(less) * look.size
            }
            row.style?["top"] = nil
            let part = try set(row, look, across: room)
            piece.add(part, x: (piece.width - part.width) * (row.has("svg-align") ? 0 : look.side), y: -(top + strut) * look.size)
        }
        return piece
    }

    /// The path of an <svg>, cut off at the end of its box as the page would: the line over a root is as long as a page.
    private func drawing(_ box: Box, width: CGFloat, height: CGFloat, em: CGFloat) throws -> Piece {
        guard let view = box.view, let size = view["viewBox"]?.split(separator: " ").compactMap({ Double($0) }), size.count == 4, size[2] > 0, size[3] > 0 else { throw Unknown() }
        let own = view["style"].flatMap { $0.hasPrefix("width:") ? Double($0.dropFirst(6).dropLast(2)) : nil }.map { CGFloat($0) * em }
        let w = own ?? width, h = height, fit = view["preserveAspectRatio"] ?? "none"
        guard w > 0, h > 0 else { return Piece() }
        var x = w / size[2], y = h / size[3], shift: CGFloat = 0
        if fit != "none" {
            x = fit.hasSuffix("slice") ? max(x, y) : min(x, y)
            y = x
            shift = (w - size[2] * x) * (fit.hasPrefix("xMid") ? 0.5 : fit.hasPrefix("xMax") ? 1 : 0)
        }
        var place = CGAffineTransform(a: x, b: 0, c: 0, d: -y, tx: shift, ty: h)
        var piece = Piece()
        for path in box.paths ?? [] {
            guard let shape = Self.path(path)?.copy(using: &place) else { throw Unknown() }
            piece.marks.append(.shape(shape.intersection(CGPath(rect: CGRect(x: 0, y: 0, width: w, height: h), transform: nil))))
        }
        return piece
    }

    /// The `d` of a <path>, as far as KaTeX uses it.
    static func path(_ d: String) -> CGPath? {
        let path = CGMutablePath()
        var numbers: [CGFloat] = [], command: Character = "M", at = CGPoint.zero, start = CGPoint.zero, bend: CGPoint?
        let needed: [Character: Int] = ["M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4, "Z": 0]

        func step() -> Bool {
            let kind = Character(command.uppercased())
            guard let count = needed[kind] else { return false }
            let from = command.isLowercase ? at : .zero
            func point(_ i: Int) -> CGPoint { CGPoint(x: from.x + numbers[i], y: from.y + numbers[i + 1]) }
            var next: CGPoint?
            switch kind {
            case "M": at = point(0); start = at; path.move(to: at); command = command == "m" ? "l" : "L"
            case "L": at = point(0); path.addLine(to: at)
            case "H": at.x = from.x + numbers[0]; path.addLine(to: at)
            case "V": at.y = from.y + numbers[0]; path.addLine(to: at)
            case "Z": path.closeSubpath(); at = start
            default:
                let first = kind == "C" ? point(0) : bend.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                next = point(count - 4)
                at = point(count - 2)
                path.addCurve(to: at, control1: first, control2: next!)
            }
            bend = next
            numbers.removeFirst(count)
            return true
        }

        for match in d.matches(of: #/[A-Za-z]|-?(?:\d+\.?\d*|\.\d+)/#) {
            if let number = Double(match.output) {
                numbers.append(CGFloat(number))
                if numbers.count == needed[Character(command.uppercased())], !step() { return nil }
            } else {
                guard numbers.isEmpty else { return nil }
                command = Character(String(match.output))
                guard needed[Character(command.uppercased())] != nil else { return nil }
                if needed[Character(command.uppercased())] == 0, !step() { return nil }
            }
        }
        return numbers.isEmpty ? path : nil
    }

    // MARK: - Fonts

    private func descriptor(_ name: String) -> CTFontDescriptor? {
        if let found = fonts[name] { return found }
        let file = try? ReaderBundle.resourceURL().appendingPathComponent("katex/fonts/KaTeX_\(name).woff2")
        let made = file.flatMap { try? Data(contentsOf: $0) }.flatMap { (CTFontManagerCreateFontDescriptorsFromData($0 as CFData) as? [CTFontDescriptor])?.first }
        fonts[name] = .some(made)
        return made
    }

    private static func glyphs(_ text: String, _ font: CTFont) -> [CGGlyph] {
        let units = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
        return glyphs
    }

    /// How wide each letter is; nil when the font does not have one of them.
    private func advances(_ text: String, _ name: String) -> [CGFloat]? {
        guard let descriptor = descriptor(name) else { return nil }
        let font = CTFontCreateWithFontDescriptor(descriptor, 1000, nil), glyphs = Self.glyphs(text, font)
        var sizes = glyphs.map { _ in CGSize.zero }
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &sizes, glyphs.count)
        var out: [CGFloat] = []
        for ((unit, glyph), size) in zip(zip(text.utf16, glyphs), sizes) {
            if glyph != 0 { out.append(size.width / 1000) } else if unit == 0x200B { out.append(0) } else if unit == 0x20 || unit == 0xA0 { out.append(0.25) } else { return nil }
        }
        return out
    }
}
