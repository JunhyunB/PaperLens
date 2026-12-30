import AppKit
import ImageIO
import WebKit

/// The pictures of a web page as files. Files the page links to are downloaded; figures drawn in the page are taken from
/// it as PDF, the way they look at that moment.
@MainActor
public final class PagePictureFiles {
    public enum Failure: LocalizedError {
        case gone, unreadable, status(Int)
        public var errorDescription: String? {
            switch self {
            case .gone: return L("The figure is no longer on the page")
            case .unreadable: return L("Couldn't read the figure file")
            case .status(let code): return L("The site did not give the figure (\(code))")
            }
        }
    }

    /// In reading order.
    public let list: [PagePicture]
    private weak var webView: WKWebView?
    private let page: URL
    private var last: Task<Void, Never>?

    /// `all`: as a video needs them, also the figures that are links (`pictures` in webpage.js).
    public init(_ webView: WKWebView, page: URL, all: Bool = false) async throws {
        self.webView = webView
        self.page = page
        guard let json = try await webView.evaluateJavaScript("window.__paperlens ? window.__paperlens.pictures(\(all)) : '[]'") as? String else { throw Failure.gone }
        list = try JSONDecoder().decode([PagePicture].self, from: Data(json.utf8))
    }

    /// Writes the file that `PagePicture.fileName` names.
    public func write(_ picture: Int, _ file: Int, to url: URL) async throws {
        guard list.indices.contains(picture) else { throw Failure.gone }
        guard list[picture].files.indices.contains(file) else { try await drawn(picture).write(to: url); return }
        do {
            let data = try await download(picture, file, list[picture].files[file])
            try Self.checked(data, for: url).write(to: url)
        } catch {
            // What the page shows is better than nothing.
            guard file == 0, let pdf = try? await drawn(picture) else { throw error }
            try Self.png(fromPDF: pdf).write(to: url)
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

    /// Longer side of a PNG made from a drawing.
    public nonisolated static let longSide: CGFloat = 3000

    public nonisolated static func png(fromPDF pdf: Data) throws -> Data {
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
}

public extension PagePictureFiles {
    /// A video needs no more, and an article can have fifty.
    nonisolated static let most = 20

    /// The figures of a page as files in `directory`, for a video. They come from a copy of the page that nobody sees, in its
    /// first state and in its own language: the page on the screen stays as the reader has it. What cannot be had is left out.
    static func take(from url: URL, paper: PaperDocument, into directory: URL) async throws -> PaperDocument {
        let session = WebPageSession()
        // The video is white.
        session.webView.appearance = NSAppearance(named: .aqua)
        try await session.load(url)
        try Task.checkCancellation()
        let files = try await PagePictureFiles(session.webView, page: url, all: true)
        var taken = paper.pictures(of: files.list, translated: false)
        taken.paper.sections = taken.paper.sections.map { section in
            var section = section
            section.blocks = zip(section.blocks, files.list).map { block, picture in
                guard case .figure(var f) = block, f.caption == nil else { return block }
                let own = picture.ownCaption, before = picture.after.flatMap { $0.isEmpty ? nil : "[no caption; it follows this text] " + $0 }
                f.label = f.label ?? own.flatMap(PagePicture.label)
                f.caption = (own ?? before).map { Paragraph(id: f.id + "-told", sentences: [Sentence(id: f.id + "-told-s1", text: $0)]) }
                return .figure(f)
            }
            return section
        }
        let chosen = Set(spread(taken.paper.figures, most).map(\.id))
        let wanted = taken.paper.figures.enumerated().filter { chosen.contains($0.element.id) }.flatMap { i, f in f.images.enumerated().map { (i, $0.offset, $0.element) } }
        await withTaskGroup(of: Void.self) { group in
            for (n, (i, k, path)) in wanted.enumerated() {
                // A page can have dozens of files: six at a time.
                if n >= 6 { await group.next() }
                if Task.isCancelled { break }
                group.addTask { @MainActor in
                    do { try await files.write(i, k, to: directory.appendingPathComponent(path)) } catch { NSLog("PaperLens figure %@ of %@: %@", path, url.absoluteString, error.localizedDescription) }
                }
            }
        }
        try Task.checkCancellation()
        // The words of each figure follow the figures: they are part of the article (`wordsID`).
        var out = taken.figuresOnly(in: directory)
        let words = Dictionary(zip(taken.paper.figures.map(\.id), files.list.map { $0.words ?? "" }), uniquingKeysWith: { a, _ in a })
        for f in out.paper.figures {
            guard let text = words[f.id], !text.isEmpty else { continue }
            out.paper.sections[0].blocks.append(.paragraph(Paragraph(id: wordsID(f.id), sentences: [Sentence(id: wordsID(f.id) + "-s1", text: text)])))
        }
        return out
    }

    internal nonisolated static func wordsID(_ figure: String) -> String { figure + "-words" }

    /// At most `most` figures from all over the text, those with a number first.
    internal nonisolated static func spread(_ figures: [Figure], _ most: Int) -> [Figure] {
        func even(_ list: [Figure], _ n: Int) -> [Figure] { list.count <= n ? list : (0..<n).map { list[$0 * list.count / n] } }
        let named = even(figures.filter { $0.label != nil }, most), rest = even(figures.filter { $0.label == nil }, most - named.count)
        let kept = Set((named + rest).map(\.id))
        return figures.filter { kept.contains($0.id) }
    }
}
