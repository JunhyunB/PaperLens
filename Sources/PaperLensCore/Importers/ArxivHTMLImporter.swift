import Foundation

/// Fetches arXiv HTML (arxiv.org/html first, then ar5iv), parses it, downloads figures,
/// and writes `translation.json` into the paper directory.
public struct ArxivHTMLImporter: Sendable {
    public struct Options: Sendable {
        public var downloadImages = true
        public var fetchMetadata = true
        public var downloadPDF = false
        /// Told about the figures that did not come, even after trying again.
        public var onMissingImages: (@Sendable ([ImageFetcher.Failure]) -> Void)?
        public init() {}
    }

    private let session: URLSession
    private static let userAgent = "PaperLens/2.0 (personal research reader; macOS)"

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public struct Fetched: Sendable {
        public var html: String
        public var finalURL: URL
        public var source: PaperSource
    }

    /// Tries arxiv.org/html then ar5iv, or only the given one. Throws `ImportError.htmlUnavailable` if neither works.
    public func fetchHTML(for id: ArxivID, from only: PaperSource? = nil) async throws -> Fetched {
        var errors: [String] = []
        for (url, source) in [(id.htmlURL, PaperSource.arxivHTML), (id.ar5ivURL, PaperSource.ar5iv)] where only == nil || only == source {
            do {
                let (data, response) = try await data(from: url)
                guard let http = response as? HTTPURLResponse else { continue }
                guard http.statusCode == 200, let html = String(data: data, encoding: .utf8) else {
                    errors.append("\(url.host ?? ""): HTTP \(http.statusCode)")
                    continue
                }
                guard html.contains("ltx_document"), html.contains("ltx_para") || html.contains("ltx_p") else {
                    errors.append(L("\(url.host ?? ""): not a LaTeXML document"))
                    continue
                }
                return Fetched(html: html, finalURL: http.url ?? url, source: source)
            } catch {
                errors.append("\(url.host ?? ""): \(error.localizedDescription)")
            }
        }
        throw ImportError.htmlUnavailable("\(id) (\(errors.joined(separator: "; ")))")
    }

    /// Full import: fetch, parse, download images, write files. Returns the document.
    public func importPaper(id: ArxivID, into directory: URL, options: Options = Options(),
                            log: (@Sendable (String) -> Void)? = nil) async throws -> PaperDocument {
        log?(L("Getting the HTML: \(id)"))
        let fetched = try await fetchHTML(for: id)
        log?(L("Source: \(fetched.source.rawValue) (\(fetched.finalURL.absoluteString))"))

        let result = try LaTeXMLParser().parse(html: fetched.html, baseURL: fetched.finalURL, source: fetched.source, arxivId: id)
        var paper = result.paper
        for w in result.warnings { log?(L("Warning: \(w)")) }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for file in result.inlineFiles {
            let url = directory.appendingPathComponent(file.relativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.contents.write(to: url, atomically: true, encoding: .utf8)
        }

        if options.downloadImages, !result.downloads.isEmpty {
            log?(L("Downloaded \(result.downloads.count, "figure")"))
            let failed = await images.fetch(result.downloads, into: directory)
            try Task.checkCancellation()
            for f in failed { log?(L("Warning: figure failed \(f.url.lastPathComponent): \(f.reason)")) }
            if !failed.isEmpty { options.onMissingImages?(failed) }
        }

        if options.fetchMetadata {
            if let meta = try? await fetchMetadata(for: id) {
                paper.meta.published = meta.published
                paper.meta.comment = meta.comment
                paper.meta.primaryCategory = meta.primaryCategory
                paper.meta.journalRef = meta.journalRef
            } else {
                log?(L("Warning: no metadata from the arXiv API"))
            }
        }

        if options.downloadPDF {
            log?(L("Downloading the PDF"))
            do {
                let (data, response) = try await data(from: id.pdfURL)
                if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                    try data.write(to: directory.appendingPathComponent("paper.pdf"), options: .atomic)
                    paper.meta.pdfPath = "paper.pdf"
                }
            } catch {
                log?(L("Warning: PDF download failed: \(error.localizedDescription)"))
            }
        }

        // Preserve an existing translation if we are re-importing the same paper.
        var translation = Translation()
        if let existing = try? PaperDocument.load(from: directory) {
            translation = existing.translation
        }
        let document = PaperDocument(paper: paper, translation: translation)
        try document.save(to: directory)
        log?(L("Saved: \(directory.appendingPathComponent(PaperDocument.fileName).path)"))
        return document
    }

    // MARK: - Figures that did not come

    public struct MissingImages: Sendable {
        public var fetched: [String] = []
        public var failed: [ImageFetcher.Failure] = []
        /// Figures the page no longer has in this form (a newer version of the paper): left alone.
        public var changed: [String] = []
    }

    private var images: ImageFetcher { ImageFetcher(session: session, userAgent: Self.userAgent) }

    /// Reads the paper's page again only to learn where its missing figures are, and downloads those.
    /// Text and translation stay as they are.
    public func fetchMissingImages(of paper: Paper, in directory: URL) async throws -> MissingImages {
        let missing = Set(paper.missingImages(in: directory))
        guard !missing.isEmpty else { return MissingImages() }
        guard let id = paper.arxivId.flatMap(ArxivID.init(parsing:)), [.arxivHTML, .ar5iv].contains(paper.source) else {
            throw ImportError.unsupportedInput(L("not an arXiv paper"))
        }
        let page = try await fetchHTML(for: id, from: paper.source)
        let parsed = try LaTeXMLParser().parse(html: page.html, baseURL: page.finalURL, source: page.source, arxivId: id)
        let plan = Self.plan(for: missing, of: paper, page: parsed.paper, downloads: parsed.downloads)
        var out = MissingImages(changed: missing.subtracting(plan.map(\.relativePath)).sorted())
        out.failed = await images.fetch(plan, into: directory)
        out.fetched = plan.map(\.relativePath).filter { path in !out.failed.contains { $0.relativePath == path } }
        return out
    }

    /// Where each missing file is on the page. A figure counts as the same one when its place in the source and
    /// its caption agree, so a newer version of the paper cannot put another picture under the old caption.
    static func plan(for missing: Set<String>, of paper: Paper, page: Paper, downloads: [LaTeXMLParser.ImageDownload]) -> [LaTeXMLParser.ImageDownload] {
        func key(_ f: Figure) -> String {
            let caption = (f.caption?.text ?? "").replacingOccurrences(of: "⟦m\\d+⟧", with: "", options: .regularExpression)
            return (f.sourceId ?? f.id) + "\n" + caption.filter { !$0.isWhitespace }
        }
        let remote = Dictionary(downloads.map { ($0.relativePath, $0.remoteURL) }, uniquingKeysWith: { a, _ in a })
        let now = Dictionary(page.figures.map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        return paper.figures.flatMap { f -> [LaTeXMLParser.ImageDownload] in
            guard let same = now[key(f)], same.images.count == f.images.count else { return [] }
            return zip(f.images, same.images).compactMap { mine, theirs in
                guard missing.contains(mine), let url = remote[theirs], (mine as NSString).pathExtension == (theirs as NSString).pathExtension else { return nil }
                return .init(remoteURL: url, relativePath: mine)
            }
        }
    }

    // MARK: - Metadata (arXiv Atom API)

    public struct Metadata: Sendable {
        public var published: String?
        public var comment: String?
        public var primaryCategory: String?
        public var journalRef: String?
    }

    public func fetchMetadata(for id: ArxivID) async throws -> Metadata {
        let (data, _) = try await data(from: id.apiURL, timeout: 15)
        guard let xml = String(data: data, encoding: .utf8) else { throw ImportError.network("metadata decode") }
        func first(_ pattern: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
                  let m = re.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
                  let r = Range(m.range(at: 1), in: xml) else { return nil }
            return TextNormalizer.collapseWhitespace(String(xml[r]))
        }
        return Metadata(published: first("<published>(.*?)</published>"),
                        comment: first("<arxiv:comment[^>]*>(.*?)</arxiv:comment>"),
                        primaryCategory: first("<arxiv:primary_category[^>]*term=\"([^\"]+)\""),
                        journalRef: first("<arxiv:journal_ref[^>]*>(.*?)</arxiv:journal_ref>"))
    }

    // MARK: - Networking

    private func data(from url: URL, timeout: TimeInterval = 60) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        return try await session.data(for: request)
    }
}
