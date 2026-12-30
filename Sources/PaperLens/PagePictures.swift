import AppKit
import PDFKit
import SwiftUI
import WebKit
import PaperLensCore

/// Pictures of a web page for the viewer, made from the page on the screen when they are asked for (`PagePictureFiles`).
@MainActor
final class WebPictures: PictureSupply {
    let document: PaperDocument
    let directory: URL
    private(set) var made: Set<String> = []
    private let files: PagePictureFiles
    /// Path -> which picture of the page, and which of its files.
    private var places: [String: (picture: Int, file: Int)] = [:]
    private var jobs: [String: Task<Void, Error>] = [:]

    init(_ webView: WKWebView, page: URL, paper: PaperDocument, translated: Bool, directory: URL) async throws {
        self.directory = directory
        files = try await PagePictureFiles(webView, page: page)
        document = paper.pictures(of: files.list, translated: translated)
        for (i, f) in document.paper.figures.enumerated() { for (k, path) in f.images.enumerated() { places[path] = (i, k) } }
    }

    func pick(_ picture: Int, _ file: Int) -> FigurePick? {
        guard document.paper.figures.indices.contains(picture) else { return nil }
        let f = document.paper.figures[picture]
        return f.images.indices.contains(file) ? FigurePick(figure: f.id, path: f.images[file]) : nil
    }

    func make(_ path: String) async throws {
        if made.contains(path) { return }
        if let job = jobs[path] { return try await job.value }
        guard let place = places[path] else { throw PagePictureFiles.Failure.gone }
        let job = Task { try await files.write(place.picture, place.file, to: directory.appendingPathComponent(path)) }
        jobs[path] = job
        defer { jobs[path] = nil }
        try await job.value
        made.insert(path)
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
