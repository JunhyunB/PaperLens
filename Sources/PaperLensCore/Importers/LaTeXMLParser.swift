import Foundation
import SwiftSoup

/// Pure parser for LaTeXML HTML (arxiv.org/html and ar5iv). No network access.
/// Produces a `Paper` whose figure image paths are already decided, plus the list of
/// downloads / inline files the importer must materialize under the paper directory.
public struct LaTeXMLParser {
    public static let extractorVersion = "latexml-1"

    public struct ImageDownload: Hashable, Sendable {
        public var remoteURL: URL
        public var relativePath: String
    }

    public struct InlineFile: Hashable, Sendable {
        public var relativePath: String
        public var contents: String
    }

    public struct Result: Sendable {
        public var paper: Paper
        public var downloads: [ImageDownload]
        public var inlineFiles: [InlineFile]
        public var warnings: [String]
    }

    public init() {}

    public func parse(html: String, baseURL: URL, source: PaperSource, arxivId: ArxivID?) throws -> Result {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        let ctx = Context(baseURL: baseURL)

        guard let root = try doc.select("article.ltx_document").first()
                ?? doc.select("div.ltx_document").first()
                ?? doc.body() else {
            throw ImportError.parse(L("The document root was not found"))
        }

        // Title
        let titleElement = try doc.select("h1.ltx_title_document").first()
        let titleText = titleElement.map { ctx.inlineText(of: $0, skipTags: true) } ?? ""
        let title = ctx.makeParagraphOrFallback(text: titleText.isEmpty ? (arxivId?.description ?? "Untitled") : titleText,
                                                sourceId: titleElement?.id())

        // Authors
        var authors: [String] = []
        for el in try doc.select("span.ltx_personname") {
            for name in ctx.authorNames(in: el) where !authors.contains(name) { authors.append(name) }
        }

        // Abstract
        var abstract: Paragraph? = nil
        if let abs = try doc.select("div.ltx_abstract").first() {
            let ps = try abs.select("p.ltx_p")
            let text = ps.isEmpty() ? ctx.inlineText(of: abs, skipTags: true)
                                    : ps.map { ctx.inlineText(of: $0, skipTags: false) }.joined(separator: " ")
            abstract = ctx.makeParagraph(text: text, sourceId: abs.id())
        }

        // Body
        var sections: [Section] = []
        var loose = Section(id: ctx.nextID("sec"), level: 1)
        for child in root.children() {
            let tag = child.tagName()
            if tag == "section" {
                if child.hasClass("ltx_bibliography") { continue }
                ctx.flush(&loose, into: &sections)
                ctx.parseSection(child, level: 1, into: &sections)
            } else if ctx.isSkippable(child) || child.hasClass("ltx_abstract") || child.hasClass("ltx_authors")
                        || tag == "h1" || child.hasClass("ltx_keywords") || child.hasClass("ltx_dates") || child.hasClass("ltx_classification") {
                continue
            } else {
                ctx.parseBlock(child, into: &loose.blocks)
            }
        }
        ctx.flush(&loose, into: &sections)

        let meta = PaperMeta(extractorVersion: Self.extractorVersion, sourceURL: baseURL.absoluteString)
        let paper = Paper(id: arxivId?.base ?? Hashing.sha256(html),
                          source: source,
                          arxivId: arxivId?.base,
                          title: title,
                          authors: authors,
                          abstract: abstract,
                          sections: sections,
                          inlineMath: ctx.inlineMath,
                          meta: meta)
        return Result(paper: paper, downloads: ctx.downloads, inlineFiles: ctx.inlineFiles, warnings: ctx.warnings)
    }

    // MARK: - Context

    final class Context {
        let baseURL: URL
        var inlineMath: [String: String] = [:]
        var downloads: [ImageDownload] = []
        var inlineFiles: [InlineFile] = []
        var warnings: [String] = []
        private var counters: [String: Int] = [:]
        private let splitter = SentenceSplitter()

        init(baseURL: URL) { self.baseURL = baseURL }

        func nextID(_ prefix: String) -> String {
            let n = (counters[prefix] ?? 0) + 1
            counters[prefix] = n
            return "\(prefix)\(n)"
        }

        func registerMath(_ latex: String) -> String {
            let id = nextID("m")
            inlineMath[id] = TextNormalizer.collapseWhitespace(latex)
            return MathPlaceholder.make(id)
        }

        func makeParagraph(text: String, sourceId: String?) -> Paragraph? {
            let pieces = splitter.split(text)
            guard !pieces.isEmpty else { return nil }
            let pid = nextID("p")
            let sentences = pieces.enumerated().map { Sentence(id: "\(pid)-s\($0.offset + 1)", text: $0.element) }
            return Paragraph(id: pid, sentences: sentences, sourceId: sourceId.flatMap { $0.isEmpty ? nil : $0 })
        }

        func makeParagraphOrFallback(text: String, sourceId: String?) -> Paragraph {
            if let p: Paragraph = makeParagraph(text: text, sourceId: sourceId) { return p }
            let pid = nextID("p")
            return Paragraph(id: pid, sentences: [Sentence(id: "\(pid)-s1", text: text)], sourceId: sourceId)
        }

        func flush(_ section: inout Section, into sections: inout [Section]) {
            if !section.isEmpty { sections.append(section) }
            section = Section(id: nextID("sec"), level: section.level)
        }

        // MARK: Skips

        func isSkippable(_ e: Element) -> Bool {
            let tag = e.tagName()
            if tag == "nav" || tag == "footer" || tag == "script" || tag == "style" { return true }
            for cls in ["ltx_page_footer", "ltx_page_header", "ltx_TOC", "ltx_rdf", "ltx_pagination", "ltx_note", "ltx_ERROR",
                        "ltx_bibliography", "ltx_navbar", "ltx_page_logo", "ltx_role_footnote", "ltx_engrafo"] {
                if e.hasClass(cls) { return true }
            }
            return false
        }

        // MARK: Sections

        func parseSection(_ el: Element, level: Int, into sections: inout [Section]) {
            var current = Section(id: nextID("sec"), level: level, sourceId: el.id())
            for child in el.children() {
                let tag = child.tagName()
                if ["h2", "h3", "h4", "h5", "h6"].contains(tag), child.hasClass("ltx_title") {
                    if current.heading == nil {
                        current.number = tagText(of: child)
                        current.heading = makeParagraph(text: inlineText(of: child, skipTags: true), sourceId: child.id())
                    } else {
                        parseBlock(child, into: &current.blocks)
                    }
                } else if tag == "section" {
                    if child.hasClass("ltx_bibliography") { continue }
                    flush(&current, into: &sections)
                    current.level = level
                    parseSection(child, level: level + 1, into: &sections)
                } else if isSkippable(child) {
                    continue
                } else {
                    parseBlock(child, into: &current.blocks)
                }
            }
            flush(&current, into: &sections)
        }

        // MARK: Blocks

        func parseBlock(_ el: Element, into blocks: inout [Block]) {
            if isSkippable(el) { return }
            let tag = el.tagName()

            if tag == "p" || (tag == "span" && el.hasClass("ltx_p")) {
                if let p = makeParagraph(text: inlineText(of: el, skipTags: false), sourceId: el.id()) {
                    blocks.append(.paragraph(p))
                }
                parsePictures(in: el, into: &blocks)
                return
            }
            if tag == "figure" {
                if el.hasClass("ltx_table") { blocks.append(parseTable(el)); return }
                if el.hasClass("ltx_figure") || el.hasClass("ltx_float") { blocks.append(parseFigureOrFloat(el)); return }
            }
            if tag == "table", el.hasClass("ltx_equation") || el.hasClass("ltx_equationgroup") {
                blocks.append(contentsOf: parseEquations(el))
                return
            }
            if tag == "math" {
                let latex = (try? el.attr("alttext")) ?? ""
                if !latex.isEmpty { blocks.append(.equation(Equation(id: nextID("eq"), latex: TextNormalizer.collapseWhitespace(latex), sourceId: el.id()))) }
                return
            }
            if tag == "ul" || tag == "ol" || tag == "dl" {
                if let list = parseList(el) { blocks.append(.list(list)) }
                return
            }
            if tag == "pre" || el.hasClass("ltx_listing") || el.hasClass("ltx_verbatim") {
                let text = (try? el.text()) ?? ""
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(.code(CodeBlock(id: nextID("code"), text: text)))
                }
                return
            }
            if tag == "table", el.hasClass("ltx_tabular") {
                blocks.append(.table(Table(id: nextID("tab"), html: cleanedHTML(el), sourceId: el.id())))
                return
            }
            if ["h2", "h3", "h4", "h5", "h6"].contains(tag) {
                if let p = makeParagraph(text: inlineText(of: el, skipTags: true), sourceId: el.id()) {
                    blocks.append(.paragraph(p))
                }
                return
            }
            if tag == "img" || tag == "svg" || tag == "object" { parsePicture(el, into: &blocks); return }
            if tag == "br" || tag == "hr" { return }

            // Generic container: ltx_para, ltx_theorem, ltx_proof, ltx_quote, minipage, flex cells ...
            let hasStructure = (try? el.select("p, div.ltx_para, figure, table, ul, ol, pre, math").isEmpty() == false) ?? false
            if hasStructure {
                for child in el.children() { parseBlock(child, into: &blocks) }
            } else {
                let text = inlineText(of: el, skipTags: false)
                if !text.isEmpty, let p = makeParagraph(text: text, sourceId: el.id()) {
                    blocks.append(.paragraph(p))
                }
                parsePictures(in: el, into: &blocks)
            }
        }

        // MARK: Boxes and pictures that stand in the text, not in a figure

        func parsePictures(in el: Element, into blocks: inout [Block]) {
            for picture in (try? el.select("svg.ltx_picture, img, object")) ?? Elements() where !isInsideSVG(picture) {
                parsePicture(picture, into: &blocks)
            }
        }

        /// LaTeXML draws a coloured box (tcolorbox) as an SVG whose title and body are HTML inside it: that is text to
        /// translate like any other. A real drawing or image becomes a figure without a caption; icons are left out.
        func parsePicture(_ el: Element, into blocks: inout [Block]) {
            if el.tagName() == "svg" {
                let parts = ((try? el.select("foreignobject").array()) ?? []).filter { part in !part.parents().contains { $0.tagName() == "foreignobject" } }
                if (1...2).contains(parts.count), parts.reduce(0, { $0 + ((try? $1.text().count) ?? 0) }) >= 20 {
                    for part in parts { parseBox(part, into: &blocks) }
                    return
                }
            }
            func size(_ name: String) -> Double? { (try? el.attr(name)).flatMap { Double($0.prefix { $0.isNumber || $0 == "." }) } }
            if let w = size("width"), let h = size("height"), max(w, h) < 48 { return }
            // Not "fig": the names of the pictures in figures are to stay the same for papers imported earlier.
            let id = nextID("pic")
            var images: [String] = [], svg: [String: String] = [:]
            addPicture(el, figure: id, index: 1, to: &images, svg: &svg)
            if !images.isEmpty { blocks.append(.figure(Figure(id: id, images: images, sourceId: el.id(), svg: svg.isEmpty ? nil : svg))) }
        }

        /// The inside of a box: `span`s with the classes that `p`, `ul` and `pre` have elsewhere.
        private func parseBox(_ el: Element, into blocks: inout [Block]) {
            if isSkippable(el) { return }
            if el.tagName() == "svg" || el.tagName() == "img" { parsePicture(el, into: &blocks); return }
            if el.hasClass("ltx_itemize") || el.hasClass("ltx_enumerate") || el.hasClass("ltx_description") {
                let id = nextID("list")
                let items = el.children().filter { $0.hasClass("ltx_item") }.compactMap { makeParagraph(text: inlineText(of: $0, skipTags: true), sourceId: $0.id()) }
                if !items.isEmpty { blocks.append(.list(ListBlock(id: id, ordered: el.hasClass("ltx_enumerate"), items: items))) }
                return
            }
            if el.hasClass("ltx_listing") {
                let lines = ((try? el.select(".ltx_listingline").array()) ?? []).map { line in
                    var text = ""
                    func walk(_ n: Node) { if let t = n as? TextNode { text += t.getWholeText() } else { n.getChildNodes().forEach(walk) } }
                    walk(line)
                    return text.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\u{a0}", with: " ")
                }
                let text = (lines.isEmpty ? (try? el.text()) ?? "" : lines.joined(separator: "\n")).trimmingCharacters(in: .newlines)
                if !text.trimmingCharacters(in: .whitespaces).isEmpty { blocks.append(.code(CodeBlock(id: nextID("code"), text: text))) }
                return
            }
            let inner = ((try? el.select("p, .ltx_p, .ltx_itemize, .ltx_enumerate, .ltx_description, .ltx_listing, svg.ltx_picture").array()) ?? []).contains { $0 !== el }
            if inner {
                for child in el.children() { parseBox(child, into: &blocks) }
            } else if let p = makeParagraph(text: inlineText(of: el, skipTags: false), sourceId: el.id()) {
                blocks.append(.paragraph(p))
            }
        }

        func parseEquations(_ table: Element) -> [Block] {
            var out: [Block] = []
            let rows = (try? table.select("tr")) ?? Elements()
            if rows.isEmpty() {
                let maths = (try? table.select("math")) ?? Elements()
                let latex = maths.compactMap { try? $0.attr("alttext") }.filter { !$0.isEmpty }.joined(separator: " ")
                if !latex.isEmpty {
                    out.append(.equation(Equation(id: nextID("eq"), latex: TextNormalizer.collapseWhitespace(latex),
                                                  number: equationNumber(in: table), sourceId: table.id())))
                }
                return out
            }
            for row in rows {
                // Skip rows that are only intertext or spacing.
                let maths = (try? row.select("math")) ?? Elements()
                let latex = maths.compactMap { try? $0.attr("alttext") }.filter { !$0.isEmpty }.joined(separator: " ")
                if latex.isEmpty {
                    let text = inlineText(of: row, skipTags: true)
                    if !text.isEmpty, let p = makeParagraph(text: text, sourceId: row.id()) { out.append(.paragraph(p)) }
                    continue
                }
                out.append(.equation(Equation(id: nextID("eq"), latex: TextNormalizer.collapseWhitespace(latex),
                                              number: equationNumber(in: row), sourceId: row.id().isEmpty ? table.id() : row.id())))
            }
            return out
        }

        func equationNumber(in el: Element) -> String? {
            guard let tag = try? el.select("span.ltx_tag_equation").first() else { return nil }
            let t = TextNormalizer.collapseWhitespace((try? tag.text()) ?? "")
            return t.isEmpty ? nil : t
        }

        func parseFigureOrFloat(_ fig: Element) -> Block {
            let figID = nextID("fig")
            var images: [String] = []
            var svgMap: [String: String] = [:]
            let candidates = (try? fig.select("img, object, svg.ltx_picture")) ?? Elements()
            var index = 0
            for el in candidates {
                // Skip SVGs nested inside another SVG (select returns descendants too).
                if el.tagName() == "svg", isInsideSVG(el) { continue }
                index += 1
                addPicture(el, figure: figID, index: index, to: &images, svg: &svgMap)
            }

            let captionElement = directChild(of: fig, tag: "figcaption") ?? (try? fig.select("figcaption").first()) ?? nil
            let (label, caption) = parseCaption(captionElement)

            if images.isEmpty, let tabular = try? fig.select("table.ltx_tabular").first() {
                return .table(Table(id: nextID("tab"), html: cleanedHTML(tabular), caption: caption, label: label, sourceId: fig.id()))
            }
            if images.isEmpty {
                // Algorithm floats and similar: keep the text.
                var text = ""
                for child in fig.children() where child.tagName() != "figcaption" {
                    text += ((try? child.text()) ?? "") + "\n"
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                var blocks: [Block] = []
                if let caption { blocks.append(.paragraph(caption)) }
                if !trimmed.isEmpty { blocks.append(.code(CodeBlock(id: nextID("code"), text: trimmed))) }
                if blocks.count == 1 { return blocks[0] }
                return .code(CodeBlock(id: nextID("code"), text: ((label ?? "") + "\n" + (caption?.text ?? "") + "\n" + trimmed).trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            return .figure(Figure(id: figID, images: images, caption: caption, label: label, sourceId: fig.id(),
                                  svg: svgMap.isEmpty ? nil : svgMap))
        }

        /// Notes a picture for download, or keeps the drawing itself.
        private func addPicture(_ el: Element, figure id: String, index: Int, to images: inout [String], svg: inout [String: String]) {
            if el.tagName() == "svg" {
                let path = "\(PaperDocument.figuresDirectoryName)/\(id)-\(index).svg"
                let drawing = svgMarkup(el)
                inlineFiles.append(InlineFile(relativePath: path, contents: drawing))
                images.append(path)
                svg[path] = drawing
                return
            }
            let raw = (try? el.attr(el.tagName() == "object" ? "data" : "src")) ?? ""
            guard !raw.isEmpty, let url = URL(string: raw, relativeTo: baseURL)?.absoluteURL else { return }
            var ext = url.pathExtension.lowercased()
            if ext.isEmpty { ext = "png" }
            let path = "\(PaperDocument.figuresDirectoryName)/\(id)-\(index).\(ext)"
            downloads.append(ImageDownload(remoteURL: url, relativePath: path))
            images.append(path)
        }

        static let svgAttributeCase: [(String, String)] = [
            ("viewbox", "viewBox"), ("preserveaspectratio", "preserveAspectRatio"), ("gradientunits", "gradientUnits"),
            ("gradienttransform", "gradientTransform"), ("patternunits", "patternUnits"), ("patterntransform", "patternTransform"),
            ("clippathunits", "clipPathUnits"), ("maskunits", "maskUnits"), ("markerwidth", "markerWidth"),
            ("markerheight", "markerHeight"), ("refx", "refX"), ("refy", "refY"), ("textlength", "textLength"),
            ("lengthadjust", "lengthAdjust"), ("spreadmethod", "spreadMethod"), ("stddeviation", "stdDeviation"),
            ("startoffset", "startOffset"), ("pathlength", "pathLength"), ("markerunits", "markerUnits"),
        ]
        static let svgTagCase: [(String, String)] = [
            ("foreignobject", "foreignObject"), ("clippath", "clipPath"), ("lineargradient", "linearGradient"),
            ("radialgradient", "radialGradient"), ("textpath", "textPath"),
        ]

        /// Standalone-valid SVG: XML syntax, xmlns declarations, camelCase attributes the HTML parser lowercased.
        func svgMarkup(_ el: Element) -> String {
            guard let clone = el.copy() as? Element else { return (try? el.outerHtml()) ?? "" }
            let doc = Document("")
            doc.outputSettings().syntax(syntax: .xml).prettyPrint(pretty: false)
            try? doc.appendChild(clone)
            if !clone.hasAttr("xmlns") { _ = try? clone.attr("xmlns", "http://www.w3.org/2000/svg") }
            if !clone.hasAttr("xmlns:xlink") { _ = try? clone.attr("xmlns:xlink", "http://www.w3.org/1999/xlink") }
            var out = (try? clone.outerHtml()) ?? ""
            for (lower, proper) in Self.svgAttributeCase {
                out = out.replacingOccurrences(of: " \(lower)=", with: " \(proper)=")
            }
            for (lower, proper) in Self.svgTagCase {
                out = out.replacingOccurrences(of: "<\(lower)", with: "<\(proper)")
                out = out.replacingOccurrences(of: "</\(lower)>", with: "</\(proper)>")
            }
            return out
        }

        func parseTable(_ fig: Element) -> Block {
            let captionElement = directChild(of: fig, tag: "figcaption") ?? (try? fig.select("figcaption").first()) ?? nil
            let (label, caption) = parseCaption(captionElement)
            if let tabular = try? fig.select("table.ltx_tabular").first() {
                return .table(Table(id: nextID("tab"), html: cleanedHTML(tabular), caption: caption, label: label, sourceId: fig.id()))
            }
            // Table given as an image.
            return parseFigureOrFloat(fig)
        }

        func parseCaption(_ el: Element?) -> (String?, Paragraph?) {
            guard let el else { return (nil, nil) }
            var label = tagText(of: el)
            if let l = label {
                label = l.trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespaces))
            }
            let text = inlineText(of: el, skipTags: true)
            return (label, makeParagraph(text: text, sourceId: el.id()))
        }

        func parseList(_ el: Element) -> ListBlock? {
            var items: [Paragraph] = []
            let listID = nextID("list")
            for li in el.children() where li.tagName() == "li" || li.tagName() == "dd" || li.tagName() == "dt" {
                let text = inlineText(of: li, skipTags: true)
                if let p = makeParagraph(text: text, sourceId: li.id()) { items.append(p) }
            }
            guard !items.isEmpty else { return nil }
            return ListBlock(id: listID, ordered: el.tagName() == "ol" || el.hasClass("ltx_enumerate"), items: items)
        }

        // MARK: Text

        /// Text of the first direct `span.ltx_tag` child ("1 ", "Figure 1: ").
        func tagText(of el: Element) -> String? {
            for child in el.children() where child.tagName() == "span" && child.hasClass("ltx_tag") {
                let t = TextNormalizer.collapseWhitespace((try? child.text()) ?? "")
                return t.isEmpty ? nil : t
            }
            return nil
        }

        /// Names inside one `ltx_personname` (several may be separated by <br>). Footnote marks dropped.
        func authorNames(in el: Element) -> [String] {
            var buffer = ""
            func walk(_ node: Node) {
                if let t = node as? TextNode { buffer += t.getWholeText(); return }
                guard let e = node as? Element else { return }
                if e.tagName() == "br" { buffer += "\n"; return }
                if e.hasClass("ltx_note") || e.tagName() == "sup" || e.hasClass("ltx_note_mark") { return }
                for child in e.getChildNodes() { walk(child) }
            }
            for child in el.getChildNodes() { walk(child) }
            return buffer.components(separatedBy: "\n")
                .map { TextNormalizer.collapseWhitespace($0).trimmingCharacters(in: CharacterSet(charactersIn: ",;")) }
                .filter { !$0.isEmpty }
        }

        func isInsideSVG(_ el: Element) -> Bool {
            var node = el.parent()
            while let current = node {
                if current.tagName() == "svg" { return true }
                node = current.parent()
            }
            return false
        }

        func directChild(of el: Element, tag: String) -> Element? {
            el.children().first { $0.tagName() == tag }
        }

        /// Inline text with math placeholders. Footnotes dropped, citations kept as text.
        func inlineText(of el: Element, skipTags: Bool) -> String {
            var out = ""
            collect(el, skipTags: skipTags, into: &out)
            return TextNormalizer.collapseWhitespace(out)
        }

        private func collect(_ el: Element, skipTags: Bool, into out: inout String) {
            var previousWasReference = false
            for node in el.getChildNodes() {
                if let text = node as? TextNode {
                    let raw = text.getWholeText()
                    // LaTeXML sometimes emits "<a class=ltx_ref>Figure 1</a>illustrates" with no space.
                    if previousWasReference, let first = raw.first, first.isLetter { out += " " }
                    out += raw
                    previousWasReference = false
                    continue
                }
                guard let e = node as? Element else { continue }
                let tag = e.tagName()
                previousWasReference = (tag == "a" && e.hasClass("ltx_ref")) || tag == "cite"
                if tag == "math" {
                    let latex = (try? e.attr("alttext")) ?? ""
                    if latex.isEmpty { out += (try? e.text()) ?? "" } else { out += registerMath(latex) }
                    continue
                }
                if e.hasClass("ltx_note") || e.hasClass("ltx_note_outer") || e.hasClass("ltx_note_mark") { continue }
                if skipTags, e.hasClass("ltx_tag") { continue }
                if tag == "br" { out += " "; continue }
                if tag == "img" || tag == "svg" || tag == "object" || tag == "script" || tag == "style" { continue }
                if tag == "table" || tag == "figure" || tag == "ul" || tag == "ol" { continue }
                collect(e, skipTags: skipTags, into: &out)
            }
        }

        func cleanedHTML(_ el: Element) -> String {
            guard let copy = el.copy() as? Element else { return (try? el.outerHtml()) ?? "" }
            if let all = try? copy.getAllElements() {
                for e in all {
                    _ = try? e.removeAttr("id")
                    _ = try? e.removeAttr("style")
                    if e.tagName() == "a" { _ = try? e.removeAttr("href") }
                }
            }
            return (try? copy.outerHtml()) ?? ""
        }
    }
}
