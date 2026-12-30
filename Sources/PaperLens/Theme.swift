import SwiftUI
import AppKit
import PaperLensCore

/// Colours, spacing and controls of the "paper and tab" look: a neutral ground with the document as a white
/// sheet on it. The reader page repeats the sheet and text colours in reader.css; keep the two in step.
enum PL {
    static func ns(_ light: Int, _ dark: Int) -> NSColor { ns(hex(light), hex(dark)) }

    static func ns(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    private static func hex(_ v: Int) -> NSColor { .hex(v) }

    static let sheetNS = ns(0xffffff, 0x171718)
    static let cardNS = ns(0xffffff, 0x1f1f20)
    static let lineNS = ns(NSColor(white: 0, alpha: 0.09), NSColor(white: 1, alpha: 0.1))
    static let hoverNS = ns(NSColor(white: 0, alpha: 0.045), NSColor(white: 1, alpha: 0.07))
    static let accentNS = ns(0x2563eb, 0x6ea2ff)
    static let textNS = ns(0x161616, 0xf4f4f5)
    static let subtleNS = ns(0x757575, 0x8b8b92)

    static let chrome = Color(nsColor: ns(0xf3f3f4, 0x0f0f10))
    static let sheet = Color(nsColor: sheetNS)
    static let card = Color(nsColor: cardNS)
    static let text = Color(nsColor: textNS)
    static let text2 = Color(nsColor: ns(0x404040, 0xcfcfd2))
    static let muted = Color(nsColor: ns(0x666666, 0xa0a0a6))
    static let subtle = Color(nsColor: subtleNS)
    static let line = Color(nsColor: lineNS)
    static let rim = Color(nsColor: ns(0xe3e3e4, 0x2b2b2d))
    static let pill = Color(nsColor: ns(0xf0f0f1, 0x2b2b2d))
    static let track = Color(nsColor: ns(0xe2e2e5, 0x333336))
    static let hover = Color(nsColor: hoverNS)
    static let accent = Color(nsColor: accentNS)
    /// Memos: apricot, the line colour of the marks in the text (reader.css and webpage.js repeat it).
    static let memoNS = ns(0xe07b39, 0xf0a070)
    static let memo = Color(nsColor: memoNS)
    /// Questions: lavender, as in the text.
    static let askNS = ns(0x8573b5, 0xb9a8e6)
    static let ask = Color(nsColor: askNS)
    /// Shadow of the left page on the right one, side by side.
    static let edgeNS = ns(NSColor(white: 0, alpha: 0.13), NSColor(white: 0, alpha: 0.5))
    /// "여기까지 읽음": the line in the text and the bar in the list (reader.css and webpage.js repeat it).
    static let readNS = ns(0xd9402f, 0xf0604f)
    static let read = Color(nsColor: readNS)
    /// Ground of the words a search found.
    static let found = Color(nsColor: ns(NSColor.systemYellow.withAlphaComponent(0.42), NSColor.systemYellow.withAlphaComponent(0.3)))
    static let good = Color(nsColor: ns(0x22a55a, 0x3ecf79))
    static let warn = Color(nsColor: ns(0xd97706, 0xfbbf24))
    static let bad = Color(nsColor: ns(0xdc2626, 0xf97373))

    static let barHeight: CGFloat = 56
    static let gap: CGFloat = 12
    static let sheetRadius: CGFloat = 18
    static let cardRadius: CGFloat = 14

    /// The selected pill gliding to its new place.
    static let glide = Animation.interpolatingSpring(mass: 0.7, stiffness: 520, damping: 38)
    /// Side columns opening and closing.
    static let fold = Animation.smooth(duration: 0.28)
}

extension NSColor {
    static func hex(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}

// MARK: - Buttons

/// Shrinks a little while pressed.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: configuration.isPressed ? 0.07 : 0.15), value: configuration.isPressed)
    }
}

/// The one strong button: black with a soft top light (white in dark mode).
struct GlossyStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    var height: CGFloat = 34
    var radius: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let stops: [Color] = dark ? [.white, Color(white: 0.91), Color(white: 0.81)] : [Color(white: 0.29), Color(white: 0.105), Color(white: 0.02)]
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(dark ? Color(white: 0.07) : .white)
            .frame(height: height)
            .background(shape.fill(LinearGradient(colors: stops, startPoint: .top, endPoint: .bottom)))
            .overlay(shape.inset(by: 1).strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 1 : 0.28), .clear], startPoint: .top, endPoint: .center), lineWidth: 1))
            .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.5) : .black, lineWidth: 1))
            .shadow(color: .black.opacity(dark ? 0.45 : 0.2), radius: 3, y: 2)
            .brightness(configuration.isPressed ? (dark ? -0.06 : 0.06) : 0)
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(shape)
    }
}

/// White button with a hairline.
struct PlainCardStyle: ButtonStyle {
    var height: CGFloat = 32

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, height: height) }

    private struct Face: View {
        let configuration: Configuration
        let height: CGFloat
        @Environment(\.isEnabled) private var enabled
        @State private var over = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: min(10, height * 0.32), style: .continuous)
            configuration.label
                .font(.system(size: height < 30 ? 12 : 13, weight: .medium))
                .foregroundStyle(PL.text)
                .lineLimit(1)
                .padding(.horizontal, height < 30 ? 9 : 12)
                .frame(height: height)
                .background(shape.fill(PL.card).shadow(color: .black.opacity(0.06), radius: 1, y: 1))
                .overlay(shape.fill(over && enabled ? PL.hover : .clear))
                .overlay(shape.strokeBorder(PL.line))
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .contentShape(shape)
                .onHover { over = $0 }
        }
    }
}

/// Square icon button that shows its ground on hover, or all the time while it is `on`.
struct IconStyle: ButtonStyle {
    var size: CGFloat = 32
    var on = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, size: size, on: on) }

    private struct Face: View {
        let configuration: Configuration
        let size: CGFloat
        let on: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var over = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: min(10, size * 0.31), style: .continuous)
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: size * 0.46, weight: .regular))
                .foregroundStyle(on ? PL.text : PL.text2)
                .frame(width: size, height: size)
                .background(shape.fill(on || (over && enabled) ? PL.hover : .clear))
                .opacity(enabled ? 1 : 0.35)
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: over)
                .contentShape(shape)
                .onHover { over = $0 }
        }
    }
}

// MARK: - Tabs

/// Text tabs with a pill that glides to the selected one.
struct PillTabs<Value: Hashable>: View {
    struct Item: Identifiable {
        var value: Value
        var title: String
        var id: Value { value }
    }

    let items: [Item]
    let selection: Value
    var raised = false
    let select: (Value) -> Void

    @Namespace private var space
    @State private var over: Value?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 3) {
            ForEach(items) { item in
                let on = item.value == selection
                Button { select(item.value) } label: {
                    Text(item.title)
                        .font(.system(size: 13, weight: on ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(on || over == item.value ? PL.text : PL.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background {
                            if on { pill.matchedGeometryEffect(id: "pill", in: space) }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(PressStyle())
                .onHover { over = $0 ? item.value : (over == item.value ? nil : over) }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(still ? nil : PL.glide, value: selection)
    }

    @ViewBuilder private var pill: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if raised {
            shape.fill(PL.card).overlay(shape.strokeBorder(PL.line)).shadow(color: .black.opacity(0.06), radius: 1, y: 1)
        } else {
            shape.fill(PL.pill)
        }
    }
}

// MARK: - Surfaces

extension View {
    /// White card with a hairline and a faint shadow; `ring` outlines the one in use.
    func card(radius: CGFloat = PL.cardRadius, ring: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(PL.card)
                .shadow(color: ring?.opacity(0.28) ?? .black.opacity(0.05), radius: ring == nil ? 1 : 7, y: ring == nil ? 1 : 3)
        }
        .overlay(shape.strokeBorder(ring ?? PL.line, lineWidth: ring == nil ? 1 : 1.5))
        .contentShape(shape)
    }

    /// The field look: a soft outer frame around a white inner one.
    func nested(inner: CGFloat = 14, pad: CGFloat = 5) -> some View {
        card(radius: inner)
            .padding(pad)
            .background(RoundedRectangle(cornerRadius: inner + pad, style: .continuous).fill(PL.hover))
    }
}

struct Bar: View {
    let value: Double
    var color = PL.accent
    var height: CGFloat = 4
    var label = L("Translation progress")

    var body: some View {
        GeometryReader { g in
            Capsule().fill(PL.track)
                .overlay(alignment: .leading) { Capsule().fill(color).frame(width: max(4, g.size.width * min(1, max(0, value)))) }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((value * 100).rounded()))%")
    }
}

extension NSColor {
    /// The light or dark side of a colour, whatever the appearance is.
    func resolved(dark: Bool) -> NSColor {
        var out = self
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance { out = self.usingColorSpace(.sRGB) ?? self }
        return out
    }
}
