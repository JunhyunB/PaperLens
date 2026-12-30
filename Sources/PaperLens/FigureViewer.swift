import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit
import PaperLensCore

/// One picture of a paper: which figure, and which of its files.
struct FigurePick: Equatable {
    var figure: String
    var path: String
}

/// The paper whose pictures are shown.
struct FigureSource {
    var id: String
    var document: PaperDocument
    var directory: URL
    /// Where viewer.html is, and the folder it may read.
    var reader: URL
    var root: URL

    /// Makes the files when they are not simply there (web pages, layout PDFs).
    var supply: PictureSupply? = nil

    func file(_ pick: FigurePick) -> URL { directory.appendingPathComponent(pick.path) }
    func name(_ pick: FigurePick) -> String { document.paper.pictureName(figure: pick.figure, path: pick.path) }
    /// Made of lines and letters, not dots: sharp at any size.
    func isDrawing(_ pick: FigurePick) -> Bool { ["svg", "pdf"].contains(file(pick).pathExtension.lowercased()) }
}

/// Makes picture files when the viewer asks for them.
@MainActor
protocol PictureSupply: AnyObject {
    /// Paths whose files are there.
    var made: Set<String> { get }
    func make(_ path: String) async throws
}

/// Shows the pictures of a paper large: over the app window, or in a window of its own (`own`).
/// The page is viewer.html; this class hands it the figures and does what a page cannot (clipboard, files, windows).
@MainActor
final class FigureViewer: NSObject, ObservableObject {
    @Published private(set) var isOpen = false
    /// Width the buttons of the bar take from the right edge; the rest of the bar moves the window.
    @Published private(set) var toolsWidth: CGFloat = 520
    /// Room for the window buttons at the left of the bar.
    var inset: CGFloat = 24 { didSet { if inset != oldValue { run("Viewer.setInset(\(inset))") } } }
    let own: Bool
    private(set) var source: FigureSource?
    private(set) var pick: FigurePick?
    var onClose: () -> Void = {}
    /// Windows that were taken out of this one.
    private(set) var windows: [FigureWindow] = []
    /// Tests copy to a clipboard of their own.
    static var clipboard = NSPasteboard.general

    private(set) lazy var webView = makeWebView()
    private let handler = MessageProxy()
    private var ready = false
    private var waiting: String?

    init(own: Bool) {
        self.own = own
        super.init()
        handler.owner = self
    }

    private func makeWebView() -> FigureWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(handler, name: "paperlens")
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        let view = FigureWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.appearance = NSAppearance(named: .darkAqua)
        view.viewer = self
        return view
    }

    // MARK: Showing

    func open(_ source: FigureSource, at pick: FigurePick) {
        self.source = source
        self.pick = pick
        guard let js = Self.openCall(source, pick, own: own, inset: inset) else { return }
        if ready { run(js) } else {
            waiting = js
            PageWords.install(in: webView)
            webView.loadFileURL(source.reader.appendingPathComponent("viewer.html"), allowingReadAccessTo: source.root)
        }
        isOpen = true
    }

    /// The page takes the app's new words the next time it is opened.
    func languageChanged() {
        close()
        ready = false
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        onClose()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.isOpen else { return }
            self.run("Viewer.clear()")
            self.source = nil
        }
    }

    /// Captions translated while a picture is open.
    func refresh(_ id: String, _ items: [TranslatedParagraph]) {
        windows.forEach { $0.viewer.refresh(id, items) }
        guard isOpen, source?.id == id else { return }
        let map = Dictionary(items.map { ($0.paragraphId, $0) }, uniquingKeysWith: { $1 })
        guard let data = try? JSONCoding.encoder.encode(map) else { return }
        run("Viewer.refresh(\(String(decoding: data, as: UTF8.self)))")
    }

    static func openCall(_ source: FigureSource, _ pick: FigurePick, own: Bool = false, inset: CGFloat = 24, plate: Bool = false) -> String? {
        var options: [String: Any] = ["basePath": source.directory.absoluteString, "figure": pick.figure, "path": pick.path,
                                      "own": own, "inset": inset, "plate": plate]
        if !plate, let supply = source.supply { options["made"] = Array(supply.made) }
        guard let doc = try? JSONCoding.encoder.encode(source.document),
              let opts = try? JSONSerialization.data(withJSONObject: options) else { return nil }
        return "Viewer.open(\(String(decoding: doc, as: UTF8.self)), \(String(decoding: opts, as: UTF8.self)))"
    }

    func run(_ js: String) {
        guard ready else { return }
        webView.evaluateJavaScript(js + "; true") { _, error in
            if let error { NSLog("viewer js error: %@", String(describing: error)) }
        }
    }

    private func tell(_ text: String) { call("toast", [text]) }

    private func call(_ function: String, _ arguments: [Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: arguments) else { return }
        run("Viewer.\(function)(...\(String(decoding: data, as: UTF8.self)))")
    }

    private func make(_ path: String, for source: FigureSource) async {
        do {
            try await source.supply?.make(path)
            call("arrived", [path])
        } catch {
            call("arrived", [path, L("Couldn't get the figure: \(error.localizedDescription)")])
        }
    }

    // MARK: Messages from the page

    fileprivate func receive(_ body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return }
        let number = { (key: String) in CGFloat((dict[key] as? NSNumber)?.doubleValue ?? 0) }
        switch type {
        case "viewerReady":
            ready = true
            if let js = waiting { waiting = nil; run(js) }
            // It may have changed while the page was loading.
            run("Viewer.setInset(\(inset))")
            return
        case "bar": toolsWidth = number("tools"); return
        case "close": close(); return
        case "closeWindow": webView.window?.close(); return
        default: break
        }
        guard let source, let figure = dict["figure"] as? String, let path = dict["path"] as? String else { return }
        let pick = FigurePick(figure: figure, path: path)
        switch type {
        case "shown":
            self.pick = pick
            if own { webView.window?.title = source.name(pick) }
        case "need": Task { await make(path, for: source) }
        case "copy": Task { await copy(pick) }
        case "save": Task { await save(pick) }
        case "detach": detach(pick, picture: CGSize(width: number("w"), height: number("h")), below: number("below"))
        case "menu": menu(pick, caption: dict["caption"] as? String ?? "", at: NSPoint(x: number("x"), y: number("y")))
        default: break
        }
    }

    private func menu(_ pick: FigurePick, caption: String, at point: NSPoint) {
        guard let source else { return }
        let menu = NSMenu()
        menu.addItem(ActionItem(L("Copy Figure"), key: "c") { [weak self] in Task { await self?.copy(pick) } })
        if !caption.isEmpty {
            menu.addItem(ActionItem(L("Copy Caption")) { [weak self] in
                Self.clipboard.clearContents()
                Self.clipboard.setString(caption, forType: .string)
                self?.tell(L("Caption copied"))
            })
        }
        menu.addItem(ActionItem(L("Save As..."), key: "s") { [weak self] in Task { await self?.save(pick) } })
        menu.addItem(.separator())
        if !own {
            menu.addItem(ActionItem(L("Open in Its Own Window")) { [weak self] in self?.run("document.getElementById('detach').click()") })
        }
        menu.addItem(ActionItem(L("Open in Default App")) { NSWorkspace.shared.open(source.file(pick)) })
        menu.addItem(ActionItem(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([source.file(pick)]) })
        shownMenu = menu
        // The page's own coordinates: a web view counts from its upper left corner, too.
        menu.popUp(positioning: nil, at: point, in: webView)
    }
    /// The last menu, for tests.
    private(set) var shownMenu: NSMenu?

    // MARK: Clipboard and files

    func copy(_ pick: FigurePick) async {
        guard let source else { return }
        do {
            let png = source.isDrawing(pick) ? try await FigureRender.png(source, pick) : try FigureRender.png(fromFile: source.file(pick))
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            // Some older apps only take TIFF.
            if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation(using: .lzw, factor: 1) { item.setData(tiff, forType: .tiff) }
            Self.clipboard.clearContents()
            Self.clipboard.writeObjects([item])
            run("Viewer.copied()")
        } catch {
            tell(L("Couldn't copy the figure: \(error.localizedDescription)"))
        }
    }

    func save(_ pick: FigurePick) async {
        guard let source, let window = webView.window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.name(pick)
        panel.canCreateDirectories = true
        if source.isDrawing(pick) {
            // A drawing can be kept as it is or made into something every app opens.
            panel.allowedContentTypes = source.file(pick).pathExtension.lowercased() == "svg" ? [.png, .pdf, .svg] : [.png, .pdf]
            panel.showsContentTypes = true
        } else {
            panel.allowedContentTypes = [UTType(filenameExtension: source.file(pick).pathExtension) ?? .png]
        }
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
        do {
            try await Self.write(source, pick, to: url)
            tell(L("Saved \(url.lastPathComponent)"))
        } catch {
            tell(L("Couldn't save: \(error.localizedDescription)"))
        }
    }

    /// Writes the picture in the form the name asks for.
    static func write(_ source: FigureSource, _ pick: FigurePick, to url: URL) async throws {
        let data: Data
        switch url.pathExtension.lowercased() {
        case "pdf" where source.isDrawing(pick): data = try await FigureRender.pdf(source, pick)
        case "png" where source.isDrawing(pick): data = try await FigureRender.png(source, pick)
        default: data = try Data(contentsOf: source.file(pick))
        }
        try data.write(to: url, options: .atomic)
    }

    // MARK: A window of its own

    private func detach(_ pick: FigurePick, picture: CGSize, below: CGFloat) {
        guard !own, let source, let main = webView.window else { return }
        let window = FigureWindow(source, pick, picture: picture, below: below, beside: main, number: windows.count)
        window.onClose = { [weak self] w in self?.windows.removeAll { $0 === w } }
        windows.append(window)
        close()
        window.window.makeKeyAndOrderFront(nil)
    }

    private final class MessageProxy: NSObject, WKScriptMessageHandler {
        weak var owner: FigureViewer?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let body = message.body
            MainActor.assumeIsolated { owner?.receive(body) }
        }
    }
}

/// Takes the keyboard as soon as it is on screen, and passes on the pinch and the two-finger double tap.
final class FigureWebView: WKWebView {
    weak var viewer: FigureViewer?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in _ = self.map { $0.window?.makeFirstResponder($0) } }
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        viewer?.run("Viewer.pinch(\(1 + event.magnification), \(p.x), \(p.y))")
    }

    override func smartMagnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        viewer?.run("Viewer.smartZoom(\(p.x), \(p.y))")
    }
}

/// Menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let work: () -> Void

    init(_ title: String, key: String = "", _ work: @escaping () -> Void) {
        self.work = work
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { work() }
}

// MARK: - Pictures from drawings

/// Turns a drawing (SVG) into a PNG or a PDF by the page that shows it: AppKit's own SVG reader loses the
/// words of drawings that carry HTML text.
@MainActor
enum FigureRender {
    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? { L("Couldn't read the figure file") }
    }

    /// Longer side of a PNG made from a drawing.
    static let longSide: CGFloat = 3000

    static func pdf(_ source: FigureSource, _ pick: FigurePick) async throws -> Data {
        let file = source.file(pick)
        if file.pathExtension.lowercased() == "pdf" { return try Data(contentsOf: file) }
        let (view, size) = try await plate(source, pick)
        let config = WKPDFConfiguration()
        config.rect = CGRect(origin: .zero, size: size)
        return try await view.pdf(configuration: config)
    }

    static func png(_ source: FigureSource, _ pick: FigurePick) async throws -> Data {
        guard source.isDrawing(pick) else { return try png(fromFile: source.file(pick)) }
        return try png(fromPDF: await pdf(source, pick))
    }

    static func png(fromPDF pdf: Data) throws -> Data {
        guard let provider = CGDataProvider(data: pdf as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else { throw Failure.unreadable }
        let box = page.getBoxRect(.mediaBox), scale = longSide / max(box.width, box.height)
        guard let context = CGContext(data: nil, width: Int((box.width * scale).rounded()), height: Int((box.height * scale).rounded()),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.unreadable }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw Failure.unreadable }
        let rep = NSBitmapImageRep(cgImage: image)
        // Keeps the size it has in the paper when it is pasted, with the finer dots.
        rep.size = box.size
        guard let data = rep.representation(using: .png, properties: [:]) else { throw Failure.unreadable }
        return data
    }

    static func png(fromFile url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        if url.pathExtension.lowercased() == "png" { return data }
        guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { throw Failure.unreadable }
        return png
    }

    /// A page out of sight with nothing but the picture, at its own size.
    private static func plate(_ source: FigureSource, _ pick: FigurePick) async throws -> (WKWebView, CGSize) {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        view.loadFileURL(source.reader.appendingPathComponent("viewer.html"), allowingReadAccessTo: source.root)
        for _ in 0..<400 {
            if (try? await view.evaluateJavaScript("!!window.Viewer")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard let open = FigureViewer.openCall(source, pick, plate: true),
              let size = try await view.callAsyncJavaScript(open + "; return await Viewer.plate()", contentWorld: .page) as? [Double],
              size.count == 2, size[0] > 0, size[1] > 0 else { throw Failure.unreadable }
        let box = CGSize(width: size[0], height: size[1])
        view.setFrameSize(CGSize(width: ceil(box.width), height: ceil(box.height)))
        try await Task.sleep(for: .milliseconds(60))
        return (view, box)
    }
}

// MARK: - Over the app window

struct FigurePage: NSViewRepresentable {
    let viewer: FigureViewer
    func makeNSView(context: Context) -> FigureWebView { viewer.webView }
    func updateNSView(_ view: FigureWebView, context: Context) {}
}

/// The app window behind the picture, out of focus and dark.
private struct DarkGround: View {
    private struct Blur: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let v = NSVisualEffectView()
            v.appearance = NSAppearance(named: .darkAqua)
            v.material = .fullScreenUI
            v.blendingMode = .withinWindow
            v.state = .active
            return v
        }
        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
    var body: some View {
        ZStack { Blur(); Color(red: 0.067, green: 0.067, blue: 0.075).opacity(0.86) }
    }
}

struct FigureOverlay: View {
    @ObservedObject var viewer: FigureViewer
    let fullScreen: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack(alignment: .topLeading) {
            if viewer.isOpen {
                ZStack(alignment: .topLeading) {
                    DarkGround()
                    FigurePage(viewer: viewer)
                    WindowDragArea().frame(height: 50).padding(.trailing, viewer.toolsWidth + 8)
                }
                .transition(.opacity)
            }
        }
        .animation(still ? nil : .easeOut(duration: 0.16), value: viewer.isOpen)
        .onChange(of: fullScreen, initial: true) { viewer.inset = fullScreen ? 24 : 98 }
    }
}

// MARK: - In a window of its own

/// Stays above the paper while the app is in front, so both can be read together; behind other apps it is
/// a window like any other.
@MainActor
final class FigureWindow {
    let window: NSWindow
    let viewer = FigureViewer(own: true)
    var onClose: (FigureWindow) -> Void = { _ in }
    private var observers: [NSObjectProtocol] = []

    private struct Content: View {
        @ObservedObject var viewer: FigureViewer
        @State private var fullScreen = false
        var body: some View {
            ZStack(alignment: .topLeading) {
                FigurePage(viewer: viewer)
                WindowDragArea().frame(height: 50).padding(.trailing, viewer.toolsWidth + 8)
            }
            .ignoresSafeArea()
            .background(WindowSetup(fullScreen: $fullScreen))
            .onChange(of: fullScreen, initial: true) { viewer.inset = fullScreen ? 24 : 98 }
        }
    }

    /// - below: the height the caption took in the app window.
    init(_ source: FigureSource, _ pick: FigurePick, picture: CGSize, below: CGFloat, beside main: NSWindow, number: Int) {
        let screen = (main.screen ?? NSScreen.main)?.visibleFrame ?? main.frame
        // 86 on each side for the arrows, 60 for the bar; a narrower window needs more lines for the caption.
        let width = min(max(picture.width + 172, 600), 960, screen.width * 0.6)
        let caption = below * max(1, min(920 / (width - 176), 1.8))
        let height = min(max(60 + (width - 172) * picture.height / max(picture.width, 1) + caption, 380), screen.height * 0.85)
        let step = CGFloat(number % 6) * 26
        let frame = NSRect(x: max(screen.minX, screen.maxX - width - 24 - step), y: max(screen.minY, main.frame.maxY - 70 - height - step), width: width, height: height)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.minSize = NSSize(width: 420, height: 300)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.106, green: 0.106, blue: 0.114, alpha: 1)
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.level = NSApp.isActive ? .floating : .normal
        window.title = source.name(pick)
        window.contentView = NSHostingView(rootView: Content(viewer: viewer))
        window.setFrame(frame, display: false)
        viewer.open(source, at: pick)

        func on(_ name: Notification.Name, _ object: Any?, _ work: @escaping @MainActor (FigureWindow) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { work(self) } }
            })
        }
        on(NSApplication.didBecomeActiveNotification, nil) { $0.window.level = .floating }
        on(NSApplication.didResignActiveNotification, nil) { $0.window.level = .normal }
        // The app ends with its main window; a picture alone must not keep it running.
        on(NSWindow.willCloseNotification, main) { $0.window.close() }
        on(NSWindow.willCloseNotification, window) { w in
            w.observers.forEach(NotificationCenter.default.removeObserver)
            w.observers = []
            w.onClose(w)
        }
    }
}

// MARK: - From the text

extension AppStore {
    func readerDidOpenImage(figure: String, path: String) {
        guard let id = selectedID, let entry = entry(id), let doc = document(for: id), let readerDirectory else { return }
        let directory = directory(for: entry)
        let source = FigureSource(id: id, document: doc.figuresOnly(in: directory), directory: directory, reader: readerDirectory, root: rootDirectory)
        figures.onClose = { [weak self] in self?.reader.rest(false) }
        reader.rest(true)
        figures.open(source, at: FigurePick(figure: figure, path: path))
    }

    /// Pictures that are not in the paper's folder: `supply` makes their files in `directory` (see `pictureFolder`).
    func showPictures(_ document: PaperDocument, in directory: URL, from supply: PictureSupply, at pick: FigurePick, then onClose: @escaping () -> Void) {
        guard let id = selectedID, let readerDirectory else { return }
        figures.onClose = onClose
        figures.open(FigureSource(id: id, document: document, directory: directory, reader: readerDirectory, root: rootDirectory, supply: supply), at: pick)
    }

    /// A new folder for picture files made for the viewer. All of them go when the app starts the next time.
    func pictureFolder() throws -> URL {
        let folder = rootDirectory.appendingPathComponent("viewer/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
