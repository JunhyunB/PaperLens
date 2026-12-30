import AppKit
import ImageIO
import PDFKit
import SwiftUI
import WebKit
import PaperLensCore

/// Pictures of a web page for the viewer. Files the page links to are downloaded; figures drawn in the page are
/// taken from the live page as PDF, the way they look at that moment.
@MainActor
final class WebPictures: PictureSupply {
    let document: PaperDocument
    let directory: URL
    private(set) var made: Set<String> = []
    private weak var webView: WKWebView?
    private let page: URL
    /// Path -> which picture of the page, and which of its files (nil: drawn in the page).
    private var places: [String: (picture: Int, file: Int?, address: String)] = [:]
    private var jobs: [String: Task<Void, Error>] = [:]
    private var last: Task<Void, Never>?

    enum Failure: LocalizedError {
        case gone, unreadable, status(Int)
        var errorDescription: String? {
            switch self {
            case .gone: return L("The figure is no longer on the page")
            case .unreadable: return L("Couldn't read the figure file")
            case .status(let code): return L("The site did not give the figure (\(code))")
            }
        }
    }

    init(_ webView: WKWebView, page: URL, paper: PaperDocument, translated: Bool, directory: URL) async throws {
        self.webView = webView
        self.page = page
        self.directory = directory
        guard let json = try await webView.evaluateJavaScript("window.__paperlens ? window.__paperlens.pictures() : '[]'") as? String else { throw Failure.gone }
        let list = try JSONDecoder().decode([PagePicture].self, from: Data(json.utf8))
        document = paper.pictures(of: list, translated: translated)
        for (i, p) in list.enumerated() {
            if p.files.isEmpty { places[p.fileName(i + 1, 0)] = (i, nil, "") }
            for (k, address) in p.files.enumerated() { places[p.fileName(i + 1, k)] = (i, k, address) }
        }
    }

    func pick(_ picture: Int, _ file: Int) -> FigurePick? {
        guard document.paper.figures.indices.contains(picture) else { return nil }
        let f = document.paper.figures[picture]
        return f.images.indices.contains(file) ? FigurePick(figure: f.id, path: f.images[file]) : nil
    }

    func make(_ path: String) async throws {
        if made.contains(path) { return }
        if let job = jobs[path] { return try await job.value }
        guard let place = places[path] else { throw Failure.gone }
        let job = Task { try await write(place, to: directory.appendingPathComponent(path)) }
        jobs[path] = job
        defer { jobs[path] = nil }
        try await job.value
        made.insert(path)
    }

    private func write(_ place: (picture: Int, file: Int?, address: String), to url: URL) async throws {
        guard let file = place.file else { try await drawn(place.picture).write(to: url); return }
        do {
            let data = try await download(place.picture, file, place.address)
            try Self.checked(data, for: url).write(to: url)
        } catch {
            // What the page shows is better than nothing.
            guard file == 0, let pdf = try? await drawn(place.picture) else { throw error }
            try FigureRender.png(fromPDF: pdf).write(to: url)
        }
    }

    private func download(_ picture: Int, _ file: Int, _ address: String) async throws -> Data {
        if address.hasPrefix("data:") {
            guard let whole = try await webView?.evaluateJavaScript("window.__paperlens.pictureData(\(picture), \(file))") as? String, let url = URL(string: whole.filter { !$0.isWhitespace }) else { throw Failure.gone }
            return try await URLSession.shared.data(from: url).0
        }
        guard let url = URL(string: address), ["https", "http"].contains(url.scheme?.lowercased()) else { throw Failure.unreadable }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(page.absoluteString, forHTTPHeaderField: "Referer")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let code = (response as? HTTPURLResponse)?.statusCode, code != 200 { throw Failure.status(code) }
        return data
    }

    /// The data when it is what the name says; an unknown kind becomes PNG.
    private static func checked(_ data: Data, for url: URL) throws -> Data {
        if url.pathExtension == "svg" {
            guard String(decoding: data.prefix(4000), as: UTF8.self).contains("<svg") else { throw Failure.unreadable }
            return data
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { throw Failure.unreadable }
        if url.pathExtension == "png", CGImageSourceGetType(source) as String? != "public.png" {
            guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { throw Failure.unreadable }
            return png
        }
        return data
    }

    /// One after the other: what floats over the page is hidden while a figure is taken.
    private func drawn(_ picture: Int) async throws -> Data {
        let before = last
        let job = Task { () -> Data in
            await before?.value
            guard let webView, webView.window != nil,
                  let r = try await webView.evaluateJavaScript("window.__paperlens ? window.__paperlens.pictureRect(\(picture)) : null") as? [Double], r.count == 4 else { throw Failure.gone }
            defer { webView.evaluateJavaScript("window.__paperlens && window.__paperlens.pictureDone()") }
            let config = WKPDFConfiguration()
            config.rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
            return try await webView.pdf(configuration: config)
        }
        last = Task { _ = await job.result }
        return try await job.value
    }
}

/// Figures of a layout PDF for the viewer, cut out of the original PDF.
@MainActor
final class LayoutPictures: PictureSupply {
    let figures: [LayoutFigure]
    let directory: URL
    private(set) var made: Set<String> = []
    private let pdf: PDFDocument

    init?(figures: [LayoutFigure], pdf url: URL, directory: URL) {
        guard let pdf = PDFDocument(url: url) else { return nil }
        self.figures = figures
        self.pdf = pdf
        self.directory = directory
    }

    func figure(at point: CGPoint, page: Int) -> LayoutFigure? { figures.first { $0.page == page && $0.rect.contains(point) } }

    func make(_ path: String) async throws {
        guard !made.contains(path), let f = figures.first(where: { $0.path == path }) else { return }
        try LayoutFigures.cut(f, from: pdf, to: directory.appendingPathComponent(path))
        made.insert(path)
    }
}

/// The web view of a page, with "large" in its menu when the pointer is on a picture.
final class PageWebView: WKWebView {
    /// Opens the picture the last right click was on; nil when there was none.
    var openPicture: (() -> Void)?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let openPicture else { return }
        menu.insertItem(ActionItem(L("View Figure"), openPicture), at: 0)
        menu.insertItem(.separator(), at: 1)
    }
}

extension WKWebView {
    /// While something covers the page it must not follow the mouse: it would still set the pointer's shape.
    func rest(_ on: Bool) {
        if responds(to: Selector(("_setIgnoresMouseMoveEvents:"))) { setValue(on, forKey: "ignoresMouseMoveEvents") }
        if !on { window?.makeFirstResponder(self) }
    }
}
