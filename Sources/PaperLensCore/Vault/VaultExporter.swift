import Foundation

/// Where things go inside the Obsidian vault.
public struct VaultConfig: Sendable, Hashable {
    public var vaultRoot: URL
    public var inboxDirectory = "10_INBOX"
    public var papersDirectory = "15_Papers"
    public var translationsDirectory = "11_Translations"
    public var templatePath = "00_System/template/inbox 논문 템플릿.md"

    public init(vaultRoot: URL) {
        self.vaultRoot = vaultRoot
    }
}

public struct VaultExportResult: Sendable, Hashable {
    public var noteURL: URL
    public var translationDirectory: URL
    public var markdownURL: URL
    public var createdNote: Bool
    public var slug: String
}

public enum VaultExportError: Error, LocalizedError {
    case vaultMissing(String)

    public var errorDescription: String? {
        switch self {
        case .vaultMissing(let p): return L("The vault folder is missing: \(p)")
        }
    }
}

public enum VaultExporter {
    /// Copies the paper directory into `11_Translations/<slug>/`, writes `번역.md`, and creates or updates the inbox note.
    public static func export(document: PaperDocument, paperDirectory: URL, config: VaultConfig, today: Date = Date()) throws -> VaultExportResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: config.vaultRoot.path) else { throw VaultExportError.vaultMissing(config.vaultRoot.path) }

        let slug = Self.slug(for: document.paper)
        let translationDir = config.vaultRoot.appendingPathComponent(config.translationsDirectory).appendingPathComponent(slug)
        try fm.createDirectory(at: translationDir, withIntermediateDirectories: true)

        // 1. Sync files (translation.json, figures/, paper.pdf).
        try syncFile(from: paperDirectory.appendingPathComponent(PaperDocument.fileName), to: translationDir.appendingPathComponent(PaperDocument.fileName))
        let figuresSrc = paperDirectory.appendingPathComponent(PaperDocument.figuresDirectoryName)
        if fm.fileExists(atPath: figuresSrc.path) {
            let figuresDst = translationDir.appendingPathComponent(PaperDocument.figuresDirectoryName)
            try fm.createDirectory(at: figuresDst, withIntermediateDirectories: true)
            for name in try fm.contentsOfDirectory(atPath: figuresSrc.path) {
                try syncFile(from: figuresSrc.appendingPathComponent(name), to: figuresDst.appendingPathComponent(name))
            }
        }
        var pdfRelative: String? = nil
        if let pdfPath = document.paper.meta.pdfPath, fm.fileExists(atPath: paperDirectory.appendingPathComponent(pdfPath).path) {
            try syncFile(from: paperDirectory.appendingPathComponent(pdfPath), to: translationDir.appendingPathComponent("paper.pdf"))
            pdfRelative = "\(config.translationsDirectory)/\(slug)/paper.pdf"
        }

        // Layout-preserving papers: the translated PDF and its sentence index travel too.
        var translatedPDFRelative: String? = nil
        if document.paper.meta.layoutPath != nil {
            for name in [TranslatedPDFRenderer.pdfFileName, LayoutModel.fileName, LayoutRenderIndex.fileName]
            where fm.fileExists(atPath: paperDirectory.appendingPathComponent(name).path) {
                try syncFile(from: paperDirectory.appendingPathComponent(name), to: translationDir.appendingPathComponent(name))
            }
            if fm.fileExists(atPath: translationDir.appendingPathComponent(TranslatedPDFRenderer.pdfFileName).path) {
                translatedPDFRelative = "\(config.translationsDirectory)/\(slug)/\(TranslatedPDFRenderer.pdfFileName)"
            }
        }

        // 2. 번역.md
        let relativeDir = "\(config.translationsDirectory)/\(slug)"
        let markdown = MarkdownRenderer.render(document: document, vaultRelativeDirectory: relativeDir, today: today)
        let markdownURL = translationDir.appendingPathComponent("번역.md")
        try markdown.write(to: markdownURL, atomically: true, encoding: .utf8)

        // 3. Inbox note (create or update frontmatter only).
        let translationLink = "[[\(relativeDir)/번역.md]]"
        let pdfLink = pdfRelative.map { "[[\($0)]]" }
        let translatedPDFLink = translatedPDFRelative.map { "[[\($0)]]" }
        if let existing = try findExistingNote(for: document.paper, config: config) {
            try mergeFrontmatter(into: existing, keys: [("번역", quote(translationLink)), ("PDF", pdfLink.map(quote)), ("번역PDF", translatedPDFLink.map(quote))])
            return VaultExportResult(noteURL: existing, translationDirectory: translationDir, markdownURL: markdownURL, createdNote: false, slug: slug)
        }

        let inboxDir = config.vaultRoot.appendingPathComponent(config.inboxDirectory)
        try fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        var noteURL = inboxDir.appendingPathComponent("\(slug).md")
        var n = 2
        while fm.fileExists(atPath: noteURL.path) {
            noteURL = inboxDir.appendingPathComponent("\(slug) \(n).md")
            n += 1
        }
        let templateURL: URL? = config.templatePath.isEmpty ? nil
            : config.templatePath.hasPrefix("/") ? URL(fileURLWithPath: config.templatePath)
            : config.vaultRoot.appendingPathComponent(config.templatePath)
        let template = templateURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? defaultTemplate
        let note = InboxNoteBuilder.build(document: document, template: template, translationLink: translationLink, pdfLink: pdfLink,
                                          translatedPDFLink: translatedPDFLink, today: today)
        try note.write(to: noteURL, atomically: true, encoding: .utf8)
        return VaultExportResult(noteURL: noteURL, translationDirectory: translationDir, markdownURL: markdownURL, createdNote: true, slug: slug)
    }

    // MARK: - Helpers

    public static func slug(for paper: Paper) -> String {
        var title = paper.title.text
        title = title.replacingOccurrences(of: ":", with: " -")
        let forbidden = CharacterSet(charactersIn: "/\\?%*|\"<>#^[]{}")
        title = String(title.unicodeScalars.filter { !forbidden.contains($0) })
        title = TextNormalizer.collapseWhitespace(title)
        if title.count > 90 {
            let cut = title.prefix(90)
            title = String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)])
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        return title.isEmpty ? (paper.arxivId ?? paper.id) : title
    }

    /// Puts figures that came later into a paper that is in the vault already. Notes and text are not touched.
    public static func addFigures(_ paths: [String], of paper: Paper, paperDirectory: URL, config: VaultConfig) throws {
        let folder = config.vaultRoot.appendingPathComponent(config.translationsDirectory).appendingPathComponent(slug(for: paper))
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(PaperDocument.fileName).path) else { return }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(PaperDocument.figuresDirectoryName), withIntermediateDirectories: true)
        for path in paths { try syncFile(from: paperDirectory.appendingPathComponent(path), to: folder.appendingPathComponent(path)) }
    }

    static func syncFile(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: src.path) else { return }
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        try fm.copyItem(at: src, to: dst)
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Looks for a note about this paper in the inbox or papers folders: same `arXiv:` id, else the
    /// same `제목:` (or file name) for papers without an arXiv id.
    static func findExistingNote(for paper: Paper, config: VaultConfig) throws -> URL? {
        let fm = FileManager.default
        let id = paper.arxivId
        let title = NormalizedText.normalizeQuery(paper.title.text)
        let slugName = slug(for: paper) + ".md"
        var titleMatch: URL? = nil
        for dir in [config.inboxDirectory, config.papersDirectory] {
            let url = config.vaultRoot.appendingPathComponent(dir)
            guard let names = try? fm.contentsOfDirectory(atPath: url.path) else { continue }
            for name in names where name.hasSuffix(".md") {
                let file = url.appendingPathComponent(name)
                guard let text = try? String(contentsOf: file, encoding: .utf8), text.hasPrefix("---") else { continue }
                let front = frontmatter(of: text)
                if let id, let v = front["arXiv"], v.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).hasPrefix(id) { return file }
                if titleMatch == nil, !title.isEmpty {
                    let noteTitle = NormalizedText.normalizeQuery((front["제목"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")))
                    if noteTitle == title || name == slugName { titleMatch = file }
                }
            }
        }
        return titleMatch
    }

    static func frontmatter(of text: String) -> [String: String] {
        guard let block = frontmatterBlock(of: text) else { return [:] }
        var out: [String: String] = [:]
        for line in block.body.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("-") else { continue }
            out[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    static func frontmatterBlock(of text: String) -> (body: String, endIndex: String.Index)? {
        guard text.hasPrefix("---\n") else { return nil }
        let afterOpen = text.index(text.startIndex, offsetBy: 4)
        guard let close = text.range(of: "\n---", range: afterOpen..<text.endIndex) else { return nil }
        return (String(text[afterOpen..<close.lowerBound]), close.upperBound)
    }

    /// Adds or replaces top-level keys in an existing note's frontmatter. Body untouched.
    static func mergeFrontmatter(into url: URL, keys: [(String, String?)]) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        guard let block = frontmatterBlock(of: text) else { return }
        var lines = block.body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (key, value) in keys {
            guard let value else { continue }
            if let i = lines.firstIndex(where: { $0.hasPrefix("\(key):") }) {
                lines[i] = "\(key): \(value)"
            } else {
                lines.append("\(key): \(value)")
            }
        }
        let rebuilt = "---\n" + lines.joined(separator: "\n") + "\n---" + text[block.endIndex...]
        if rebuilt != text { try rebuilt.write(to: url, atomically: true, encoding: .utf8) }
    }

    static let defaultTemplate = """
    ---
    제목: ""
    저자: [""]
    기관/학회: ""
    발표연도:
    arXiv: ""
    링크: ""
    읽기상태: "pending"
    우선순위: "medium"
    tags:
      - Paper
    ---

    ## TL;DR
    -

    ## Why Read This
    -

    ## Key Points (읽은 후 작성)
    -
    -
    -

    ## Method
    -

    ## Results
    -

    ## Questions
    -

    ## 연결
    -

    ---
    *추가일: {{date}}*
    """
}

// MARK: - Inbox note

enum InboxNoteBuilder {
    static func build(document: PaperDocument, template: String, translationLink: String, pdfLink: String?,
                      translatedPDFLink: String? = nil, today: Date) -> String {
        let paper = document.paper
        let body: String
        if let block = VaultExporter.frontmatterBlock(of: template) {
            body = String(template[block.endIndex...])
        } else {
            body = template
        }

        let year = paper.meta.published.flatMap { Int($0.prefix(4)) }
        let venue = paper.meta.journalRef ?? ""
        var fm: [String] = []
        fm.append("제목: \(VaultExporter.quote(paper.title.text))")
        fm.append("저자: [" + paper.authors.map(VaultExporter.quote).joined(separator: ", ") + "]")
        fm.append("기관/학회: \(VaultExporter.quote(venue))")
        fm.append("발표연도: \(year.map(String.init) ?? "")")
        fm.append("arXiv: \(VaultExporter.quote(paper.arxivId ?? ""))")
        fm.append("링크: \(VaultExporter.quote(paper.arxivId.map { "https://arxiv.org/abs/\($0)" } ?? (paper.meta.sourceURL ?? "")))")
        fm.append("읽기상태: \"pending\"")
        fm.append("우선순위: \"medium\"")
        fm.append("tags:")
        fm.append("  - Paper")
        fm.append("번역: \(VaultExporter.quote(translationLink))")
        if let pdfLink { fm.append("PDF: \(VaultExporter.quote(pdfLink))") }
        if let translatedPDFLink { fm.append("번역PDF: \(VaultExporter.quote(translatedPDFLink))") }

        var out = "---\n" + fm.joined(separator: "\n") + "\n---" + body

        // TL;DR from the translated abstract (first two sentences), else the English abstract.
        let tldr: String? = {
            guard let abstract = paper.abstract else { return nil }
            if let t = document.translation.paragraphs[abstract.id], t.status == .done, !t.sentences.isEmpty {
                return document.joined(Array(t.sentences.prefix(2)))
            }
            return abstract.sentences.prefix(2).map(\.text).joined(separator: " ")
        }()
        if let tldr {
            let rendered = MarkdownRenderer.inline(tldr, inlineMath: paper.inlineMath)
            out = out.replacingOccurrences(of: "## TL;DR\n- \n", with: "## TL;DR\n- \(rendered)\n")
            out = out.replacingOccurrences(of: "## TL;DR\n-\n", with: "## TL;DR\n- \(rendered)\n")
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        out = out.replacingOccurrences(of: "{{date}}", with: formatter.string(from: today))
        return VaultExporter.fixBlankBullets(out)
    }
}

extension VaultExporter {
    /// Vault rule: an empty bullet is "- " (dash + space), never a bare "-".
    static func fixBlankBullets(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0 == "-" ? "- " : String($0) }
            .joined(separator: "\n")
    }
}

// MARK: - Markdown rendering of the translated paper

public enum MarkdownRenderer {
    /// The note in the vault: frontmatter with the vault's own names, and wiki links to the figures.
    public static func render(document: PaperDocument, vaultRelativeDirectory: String, today: Date) -> String {
        let paper = document.paper
        var lines: [String] = []

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let providers = Set(document.translation.paragraphs.values.map(\.provider)).sorted().joined(separator: ", ")
        let progress = document.progress

        lines.append("---")
        lines.append("제목: \(VaultExporter.quote(paper.title.text))")
        lines.append("arXiv: \(VaultExporter.quote(paper.arxivId ?? ""))")
        lines.append("링크: \(VaultExporter.quote(paper.arxivId.map { "https://arxiv.org/abs/\($0)" } ?? ""))")
        lines.append("번역엔진: \(VaultExporter.quote(providers))")
        lines.append("번역완료: \(progress.done)/\(progress.total)")
        lines.append("생성일: \(formatter.string(from: today))")
        lines.append("tags:")
        lines.append("  - PaperLens")
        lines.append("---")
        lines.append("")
        lines += body(document, abstract: "초록") { _, image in "![[\(vaultRelativeDirectory)/\(image)]]" }
        return VaultExporter.fixBlankBullets(lines.joined(separator: "\n")) + "\n"
    }

    /// Ordinary Markdown for the plain folder: no frontmatter, and figures by their place beside the file.
    static func renderPlain(document: PaperDocument) -> String {
        let link = document.paper.arxivId.map { "https://arxiv.org/abs/\($0)" } ?? document.paper.meta.sourceURL.flatMap { $0.hasPrefix("http") ? $0 : nil }
        let lines = body(document, abstract: "Abstract", plain: true, link: link) { label, image in
            "![\(label ?? "")](\(image.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "()"))) ?? image))"
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// - picture: a figure's label and the path of one of its images.
    private static func body(_ document: PaperDocument, abstract heading: String, plain: Bool = false, link: String? = nil, picture: (String?, String) -> String) -> [String] {
        let paper = document.paper
        let tr = document.translation
        var lines: [String] = []

        func text(of p: Paragraph) -> String {
            if let t = tr.paragraphs[p.id], t.status == .done, !t.sentences.isEmpty {
                return inline(document.joined(t.sentences), inlineMath: paper.inlineMath)
            }
            return inline(p.text, inlineMath: paper.inlineMath)
        }

        let title = text(of: paper.title)
        lines.append("# \(title)")
        // The original under it, unless the translation left it as it is. The vault's file always has both.
        if !plain || title != paper.title.text { lines.append(""); lines.append("*\(paper.title.text)*") }
        if !paper.authors.isEmpty { lines.append(""); lines.append(paper.authors.joined(separator: ", ")) }
        if let link { lines.append(""); lines.append("<\(link)>") }
        lines.append("")
        if let abstract = paper.abstract {
            lines.append("## \(heading)")
            lines.append("")
            lines.append(text(of: abstract))
            lines.append("")
        }

        for section in paper.sections {
            if let heading = section.heading {
                let hashes = String(repeating: "#", count: min(6, section.level + 1))
                let number = section.number.map { "\($0) " } ?? ""
                lines.append("\(hashes) \(number)\(text(of: heading))")
                lines.append("")
            }
            for block in section.blocks {
                switch block {
                case .paragraph(let p):
                    lines.append(text(of: p)); lines.append("")
                case .equation(let e):
                    lines.append("$$"); lines.append(e.latex); lines.append("$$")
                    if let n = e.number { lines.append("") ; lines.append("*\(n)*") }
                    lines.append("")
                case .figure(let f):
                    for img in f.images { lines.append(picture(f.label, img)) }
                    if f.caption != nil || f.label != nil {
                        let label = f.label.map { "**\($0).** " } ?? ""
                        lines.append(""); lines.append(label + (f.caption.map(text(of:)) ?? ""))
                    }
                    lines.append("")
                case .table(let t):
                    if t.caption != nil || t.label != nil {
                        let label = t.label.map { "**\($0).** " } ?? ""
                        lines.append(label + (t.caption.map(text(of:)) ?? "")); lines.append("")
                    }
                    lines.append(t.html); lines.append("")
                case .list(let l):
                    for (i, item) in l.items.enumerated() {
                        lines.append(l.ordered ? "\(i + 1). \(text(of: item))" : "- \(text(of: item))")
                    }
                    lines.append("")
                case .code(let c):
                    lines.append("```"); lines.append(c.text); lines.append("```"); lines.append("")
                }
            }
        }
        return lines
    }

    /// Replaces ⟦m12⟧ with `$latex$` for Obsidian.
    public static func inline(_ text: String, inlineMath: [String: String]) -> String {
        var out = text
        for id in MathPlaceholder.ids(in: text) {
            guard let latex = inlineMath[id] else { continue }
            out = out.replacingOccurrences(of: MathPlaceholder.make(id), with: "$\(latex)$")
        }
        return out
    }
}
