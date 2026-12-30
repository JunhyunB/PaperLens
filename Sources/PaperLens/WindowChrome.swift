import SwiftUI
import AppKit

/// The outline of the document sheet together with the tab standing on its upper edge, as one path, so there
/// is no seam between the two. The rectangle it is given includes the bar the tab stands in.
struct SheetShape: Shape {
    /// Left edge of the sheet and of the tab; the tab is flush with the sheet when they are equal.
    var left: CGFloat
    var tabLeft: CGFloat
    var tabWidth: CGFloat
    var right: CGFloat
    var tabTop: CGFloat = 10
    var top: CGFloat = PL.barHeight
    var bottom: CGFloat = PL.gap
    var radius: CGFloat = PL.sheetRadius
    /// Width of the curve from the tab down to the sheet.
    var slope: CGFloat = 40

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(left, tabLeft), .init(tabWidth, right)) }
        set { left = newValue.first.first; tabLeft = newValue.first.second; tabWidth = newValue.second.first; right = newValue.second.second }
    }

    func path(in rect: CGRect) -> Path {
        let x0 = rect.minX + left, x1 = max(rect.maxX - right, x0 + 80)
        let y0 = rect.minY + top, y1 = rect.maxY - bottom, t = rect.minY + tabTop
        let r = min(radius, (y1 - y0) / 2)
        let a = rect.minX + tabLeft, b = min(a + tabWidth, x1 - slope - r)
        let k: CGFloat = 0.5
        var p = Path()
        p.move(to: CGPoint(x: x0, y: y1 - r))
        if a - x0 < 1 {
            p.addLine(to: CGPoint(x: x0, y: t + r))
            p.addArc(tangent1End: CGPoint(x: x0, y: t), tangent2End: CGPoint(x: x0 + r, y: t), radius: r)
        } else {
            // Room for the corner and the curve grows with the distance, so the change is continuous.
            let room = a - x0, c = min(r, room * 0.4), s = min(slope, room - c)
            p.addLine(to: CGPoint(x: x0, y: y0 + c))
            p.addArc(tangent1End: CGPoint(x: x0, y: y0), tangent2End: CGPoint(x: x0 + c, y: y0), radius: c)
            p.addLine(to: CGPoint(x: a - s, y: y0))
            p.addCurve(to: CGPoint(x: a, y: t), control1: CGPoint(x: a - s * k, y: y0), control2: CGPoint(x: a - s * k, y: t))
        }
        p.addLine(to: CGPoint(x: b, y: t))
        p.addCurve(to: CGPoint(x: b + slope, y: y0), control1: CGPoint(x: b + slope * k, y: t), control2: CGPoint(x: b + slope * k, y: y0))
        p.addLine(to: CGPoint(x: x1 - r, y: y0))
        p.addArc(tangent1End: CGPoint(x: x1, y: y0), tangent2End: CGPoint(x: x1, y: y0 + r), radius: r)
        p.addLine(to: CGPoint(x: x1, y: y1 - r))
        p.addArc(tangent1End: CGPoint(x: x1, y: y1), tangent2End: CGPoint(x: x1 - r, y: y1), radius: r)
        p.addLine(to: CGPoint(x: x0 + r, y: y1))
        p.addArc(tangent1End: CGPoint(x: x0, y: y1), tangent2End: CGPoint(x: x0, y: y1 - r), radius: r)
        p.closeSubpath()
        return p
    }
}

/// Moves the window when its empty bar is dragged, and follows the system's double-click setting.
struct WindowDragArea: NSViewRepresentable {
    final class Area: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2 else { window?.performDrag(with: event); return }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
            case "Minimize": window?.performMiniaturize(nil)
            case "None": break
            default: window?.performZoom(nil)
            }
        }
    }

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) {}
}

/// Hides the system title bar behind the content and centres the window buttons in our own, taller bar.
struct WindowSetup: NSViewRepresentable {
    @Binding var fullScreen: Bool
    var onWindow: (NSWindow) -> Void = { _ in }

    final class Probe: NSView {
        var onFullScreen: (Bool) -> Void = { _ in }
        var onWindow: (NSWindow) -> Void = { _ in }
        private var observers: [NSObjectProtocol] = []
        private var placing = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            onWindow(window)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = false
            // AppKit puts the buttons back whenever it lays out the title bar.
            for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didChangeBackingPropertiesNotification,
                         NSWindow.didUpdateNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.placeButtons() }
                })
            }
            for (name, on) in [(NSWindow.willEnterFullScreenNotification, true), (NSWindow.willExitFullScreenNotification, false)] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onFullScreen(on) }
                })
            }
            for button in buttons(of: window) {
                button.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: button, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.placeButtons() }
                })
            }
            placeButtons()
            DispatchQueue.main.async { [weak self] in self?.placeButtons() }
        }

        private func buttons(of window: NSWindow) -> [NSButton] {
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(window.standardWindowButton)
        }

        private func placeButtons() {
            guard !placing, let window, !window.styleMask.contains(.fullScreen) else { return }
            let list = buttons(of: window)
            guard let bar = list.first?.superview, let container = bar.superview else { return }
            placing = true
            var moved = false
            defer {
                placing = false
                // AppKit may be in the middle of its own layout and move a button after this: look once more when it is done.
                if moved { DispatchQueue.main.async { [weak self] in self?.placeButtons() } }
            }
            var frame = container.frame
            frame.size.height = PL.barHeight
            frame.origin.y = window.frame.height - PL.barHeight
            if container.frame != frame { container.frame = frame; moved = true }
            for (i, button) in list.enumerated() {
                let origin = NSPoint(x: 20 + CGFloat(i) * 20, y: ((bar.bounds.height - button.frame.height) / 2).rounded())
                if button.frame.origin != origin { button.setFrameOrigin(origin); moved = true }
            }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onFullScreen = { fullScreen = $0 }
        view.onWindow = onWindow
        return view
    }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// Invisible handle for changing the width of a side column. `edge` is the side of the column it sits on.
struct ColumnHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    let edge: HorizontalEdge
    @State private var start: Double?

    var body: some View {
        Color.clear
            .frame(width: 10)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let from = start ?? width
                    start = from
                    width = min(range.upperBound, max(range.lowerBound, from + (edge == .trailing ? 1 : -1) * g.translation.width))
                }
                .onEnded { _ in start = nil })
    }
}
