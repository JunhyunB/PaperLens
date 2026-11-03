import Foundation

/// Fetches arXiv HTML (arxiv.org/html first, then ar5iv), parses it, downloads figures,
/// and writes `translation.json` into the paper directory.
public struct ArxivHTMLImporter: Sendable {
    public struct Options: Sendable {
        public var downloadImages = true
        public var fetchMetadata = true
        public var downloadPDF = false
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

    /// Tries arxiv.org/html then ar5iv. Throws `ImportError.htmlUnavailable` if neither works.
    public func fetchHTML(for id: ArxivID) async throws -> Fetched {
        var errors: [String] = []
        for (url, source) in [(id.htmlURL, PaperSource.arxivHTML), (id.ar5ivURL, PaperSource.ar5iv)] {
            do {
                let (data, response) = try await data(from: url)
                guard let http = response as? HTTPURLResponse else { continue }
                guard http.statusCode == 200, let html = String(data: data, encoding: .utf8) else {
                    errors.append("\(url.host ?? ""): HTTP \(http.statusCode)")
                    continue
                }
                guard html.contains("ltx_document"), html.contains("ltx_para") || html.contains("ltx_p") else {
                    errors.append("\(url.host ?? ""): LaTeXML 문서가 아님")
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
        log?("HTML 가져오는 중: \(id)")
        let fetched = try await fetchHTML(for: id)
        log?("소스: \(fetched.source.rawValue) (\(fetched.finalURL.absoluteString))")

        let result = try LaTeXMLParser().parse(html: fetched.html, baseURL: fetched.finalURL, source: fetched.source, arxivId: id)
        var paper = result.paper
        for w in result.warnings { log?("경고: \(w)") }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for file in result.inlineFiles {
            let url = directory.appendingPathComponent(file.relativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.contents.write(to: url, atomically: true, encoding: .utf8)
        }

        if options.downloadImages, !result.downloads.isEmpty {
            log?("그림 \(result.downloads.count)개 다운로드")
            await downloadAll(result.downloads, into: directory, log: log)
        }

        if options.fetchMetadata {
            if let meta = try? await fetchMetadata(for: id) {
                paper.meta.published = meta.published
                paper.meta.comment = meta.comment
                paper.meta.primaryCategory = meta.primaryCategory
                paper.meta.journalRef = meta.journalRef
            } else {
                log?("경고: arXiv API 메타데이터를 받지 못함")
            }
        }

        if options.downloadPDF {
            log?("PDF 다운로드")
            do {
                let (data, response) = try await data(from: id.pdfURL)
                if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                    try data.write(to: directory.appendingPathComponent("paper.pdf"), options: .atomic)
                    paper.meta.pdfPath = "paper.pdf"
                }
            } catch {
                log?("경고: PDF 다운로드 실패: \(error.localizedDescription)")
            }
        }

        // Preserve an existing translation if we are re-importing the same paper.
        var translation = Translation()
        if let existing = try? PaperDocument.load(from: directory) {
            translation = existing.translation
        }
        let document = PaperDocument(paper: paper, translation: translation)
        try document.save(to: directory)
        log?("저장: \(directory.appendingPathComponent(PaperDocument.fileName).path)")
        return document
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

    private func downloadAll(_ downloads: [LaTeXMLParser.ImageDownload], into directory: URL,
                             log: (@Sendable (String) -> Void)?) async {
        await withTaskGroup(of: Void.self) { group in
            var iterator = downloads.makeIterator()
            var active = 0
            func launch(_ d: LaTeXMLParser.ImageDownload) {
                group.addTask {
                    do {
                        let (data, response) = try await self.data(from: d.remoteURL)
                        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                            log?("경고: 그림 실패 \(d.remoteURL.lastPathComponent)")
                            return
                        }
                        let target = directory.appendingPathComponent(d.relativePath)
                        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try data.write(to: target, options: .atomic)
                    } catch {
                        log?("경고: 그림 실패 \(d.remoteURL.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
            while active < 4, let next = iterator.next() { launch(next); active += 1 }
            while await group.next() != nil {
                if let next = iterator.next() { launch(next) }
            }
        }
    }
}
