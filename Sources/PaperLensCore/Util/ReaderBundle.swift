import Foundation

/// Access to the bundled reader (reader.html / reader.css / reader.js / katex) and helpers to
/// install it next to papers and to write standalone preview pages.
public enum ReaderBundle {
    public static let directoryName = "reader"

    /// The reader assets inside the package resource bundle.
    public static func resourceURL() throws -> URL {
        guard let url = Bundle.module.url(forResource: "Reader", withExtension: nil) else {
            throw NSError(domain: "PaperLens", code: 1, userInfo: [NSLocalizedDescriptionKey: L("The reader files were not found")])
        }
        return url
    }

    /// A short hash of the pages, used to detect stale installed copies.
    public static func version() throws -> String {
        let root = try resourceURL()
        var data = Data()
        for name in ["words.js", "marks.js", "reader.js", "reader.css", "reader.html", "viewer.js", "viewer.css", "viewer.html", "drawing.css",
                     "chat.js", "chat.css", "chat.html", "marked/marked.umd.js", "film.js", "film.css", "film.html"] {
            data.append((try? Data(contentsOf: root.appendingPathComponent(name))) ?? Data())
        }
        return String(Hashing.sha256(data).prefix(12))
    }

    /// Copies the reader into `<destination>/reader/` when missing or stale. Returns the installed directory.
    @discardableResult
    public static func install(into destination: URL) throws -> URL {
        let fm = FileManager.default
        let target = destination.appendingPathComponent(directoryName, isDirectory: true)
        let stamp = target.appendingPathComponent(".version")
        let current = try version()
        if let existing = try? String(contentsOf: stamp, encoding: .utf8), existing == current,
           fm.fileExists(atPath: target.appendingPathComponent("reader.js").path) {
            return target
        }
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try fm.copyItem(at: try resourceURL(), to: target)
        try current.write(to: stamp, atomically: true, encoding: .utf8)
        return target
    }

    /// Writes `<paperDirectory>/preview.html` that boots the reader with the document.
    /// `readerHref` is how the page reaches the reader directory (relative like "reader" or an absolute file URL).
    @discardableResult
    public static func writePreview(document: PaperDocument, paperDirectory: URL, readerHref: String,
                                    mode: String = "translation") throws -> URL {
        let json = try JSONCoding.encoder.encode(document)
        let jsonText = String(decoding: json, as: UTF8.self)
            .replacingOccurrences(of: "</script", with: "<\\/script")
        let title = document.paper.title.text.replacingOccurrences(of: "<", with: "&lt;")
        let html = """
        <!doctype html>
        <html lang="en" class="pl-mode-\(mode)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <title>\(title)</title>
        <link rel="stylesheet" href="\(readerHref)/katex/katex.min.css">
        <link rel="stylesheet" href="\(readerHref)/reader.css">
        <link rel="stylesheet" href="\(readerHref)/drawing.css">
        <script src="\(readerHref)/katex/katex.min.js"></script>
        <script>window.__PAPERLENS_BOOT__ = { document: \(jsonText), options: { basePath: "./", mode: "\(mode)", embedded: false } };</script>
        <script src="\(readerHref)/words.js"></script>
        <script src="\(readerHref)/marks.js"></script>
        <script src="\(readerHref)/reader.js"></script>
        </head>
        <body>
        <main id="pl-doc" class="pl-doc"></main>
        </body>
        </html>
        """
        let url = paperDirectory.appendingPathComponent("preview.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
