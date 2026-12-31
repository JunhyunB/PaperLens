import Foundation

// MARK: - Translatable unit

public struct Sentence: Codable, Hashable, Sendable {
    public var id: String
    public var text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

/// Every translatable thing (title, abstract, heading, body paragraph, caption, list item)
/// is a Paragraph. Translation, alignment and caching all work on this one type.
public struct Paragraph: Codable, Hashable, Sendable {
    public var id: String
    public var sentences: [Sentence]
    public var sourceId: String?

    public init(id: String, sentences: [Sentence], sourceId: String? = nil) {
        self.id = id
        self.sentences = sentences
        self.sourceId = sourceId
    }

    public var text: String { sentences.map(\.text).joined(separator: " ") }
    public var sentenceIDs: [String] { sentences.map(\.id) }
}

// MARK: - Blocks

public struct Equation: Codable, Hashable, Sendable {
    public var id: String
    public var latex: String
    public var number: String?
    public var sourceId: String?

    public init(id: String, latex: String, number: String? = nil, sourceId: String? = nil) {
        self.id = id
        self.latex = latex
        self.number = number
        self.sourceId = sourceId
    }
}

public struct Figure: Codable, Hashable, Sendable {
    public var id: String
    /// Paths relative to the paper directory, e.g. "figures/fig1-1.png".
    public var images: [String]
    public var caption: Paragraph?
    /// "Figure 1"
    public var label: String?
    public var sourceId: String?
    /// Inline SVG markup keyed by image path (TikZ pictures). The reader inserts these directly.
    public var svg: [String: String]?

    public init(id: String, images: [String], caption: Paragraph? = nil, label: String? = nil, sourceId: String? = nil,
                svg: [String: String]? = nil) {
        self.id = id
        self.images = images
        self.caption = caption
        self.label = label
        self.sourceId = sourceId
        self.svg = svg
    }
}

public struct Table: Codable, Hashable, Sendable {
    public var id: String
    /// Original `<table>` HTML (MathML inside is rendered natively by WebKit).
    public var html: String
    public var caption: Paragraph?
    public var label: String?
    public var sourceId: String?

    public init(id: String, html: String, caption: Paragraph? = nil, label: String? = nil, sourceId: String? = nil) {
        self.id = id
        self.html = html
        self.caption = caption
        self.label = label
        self.sourceId = sourceId
    }
}

public struct ListBlock: Codable, Hashable, Sendable {
    public var id: String
    public var ordered: Bool
    public var items: [Paragraph]

    public init(id: String, ordered: Bool, items: [Paragraph]) {
        self.id = id
        self.ordered = ordered
        self.items = items
    }
}

public struct CodeBlock: Codable, Hashable, Sendable {
    public var id: String
    public var text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

public enum Block: Hashable, Sendable {
    case paragraph(Paragraph)
    case equation(Equation)
    case figure(Figure)
    case table(Table)
    case list(ListBlock)
    case code(CodeBlock)

    /// Translatable paragraphs inside this block, in reading order.
    public var paragraphs: [Paragraph] {
        switch self {
        case .paragraph(let p): return [p]
        case .equation, .code: return []
        case .figure(let f): return f.caption.map { [$0] } ?? []
        case .table(let t): return t.caption.map { [$0] } ?? []
        case .list(let l): return l.items
        }
    }

    public var id: String {
        switch self {
        case .paragraph(let p): return p.id
        case .equation(let e): return e.id
        case .figure(let f): return f.id
        case .table(let t): return t.id
        case .list(let l): return l.id
        case .code(let c): return c.id
        }
    }
}

extension Block: Codable {
    private enum CodingKeys: String, CodingKey { case type }
    private enum Kind: String, Codable { case paragraph, equation, figure, table, list, code }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .paragraph: self = .paragraph(try Paragraph(from: decoder))
        case .equation: self = .equation(try Equation(from: decoder))
        case .figure: self = .figure(try Figure(from: decoder))
        case .table: self = .table(try Table(from: decoder))
        case .list: self = .list(try ListBlock(from: decoder))
        case .code: self = .code(try CodeBlock(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .paragraph(let v): try container.encode(Kind.paragraph, forKey: .type); try v.encode(to: encoder)
        case .equation(let v): try container.encode(Kind.equation, forKey: .type); try v.encode(to: encoder)
        case .figure(let v): try container.encode(Kind.figure, forKey: .type); try v.encode(to: encoder)
        case .table(let v): try container.encode(Kind.table, forKey: .type); try v.encode(to: encoder)
        case .list(let v): try container.encode(Kind.list, forKey: .type); try v.encode(to: encoder)
        case .code(let v): try container.encode(Kind.code, forKey: .type); try v.encode(to: encoder)
        }
    }
}

// MARK: - Sections and paper

public struct Section: Codable, Hashable, Sendable {
    public var id: String
    /// 1 = section, 2 = subsection, ...
    public var level: Int
    /// "1", "3.2", "Appendix A"
    public var number: String?
    public var heading: Paragraph?
    public var blocks: [Block]
    public var sourceId: String?

    public init(id: String, level: Int, number: String? = nil, heading: Paragraph? = nil, blocks: [Block] = [], sourceId: String? = nil) {
        self.id = id
        self.level = level
        self.number = number
        self.heading = heading
        self.blocks = blocks
        self.sourceId = sourceId
    }

    public var isEmpty: Bool { heading == nil && blocks.isEmpty }
}

public enum PaperSource: String, Codable, Sendable {
    case arxivHTML = "arxiv-html"
    case ar5iv
    case pdf
    /// A live web page translated in place (see WebPageImporter).
    case web
}

public struct PaperMeta: Codable, Hashable, Sendable {
    public var fetchedAt: Date
    public var extractorVersion: String
    public var sourceURL: String?
    public var pdfPath: String?
    public var published: String?
    public var comment: String?
    public var primaryCategory: String?
    public var journalRef: String?
    /// Paragraph ids whose garbled PDF math was rebuilt as LaTeX by the model (see MathRestorer).
    public var restoredMath: [String]?
    /// Paragraph ids with indices or exponents that the text of the PDF has as plain letters (see LayoutIndices).
    public var hiddenMath: [String]?
    /// "layout.json" for layout-preserving PDF papers (see LayoutExtractor).
    public var layoutPath: String?
    /// "web.json" for web pages translated in place (see WebPageIndex).
    public var webIndexPath: String?

    public init(fetchedAt: Date = Date(), extractorVersion: String, sourceURL: String? = nil, pdfPath: String? = nil,
                published: String? = nil, comment: String? = nil, primaryCategory: String? = nil, journalRef: String? = nil) {
        self.fetchedAt = fetchedAt
        self.extractorVersion = extractorVersion
        self.sourceURL = sourceURL
        self.pdfPath = pdfPath
        self.published = published
        self.comment = comment
        self.primaryCategory = primaryCategory
        self.journalRef = journalRef
    }
}

public struct Paper: Codable, Hashable, Sendable {
    public var id: String
    public var source: PaperSource
    public var arxivId: String?
    public var title: Paragraph
    public var authors: [String]
    public var abstract: Paragraph?
    public var sections: [Section]
    /// Placeholder id ("m12") -> LaTeX. Sentences contain "⟦m12⟧".
    public var inlineMath: [String: String]
    public var meta: PaperMeta

    public init(id: String, source: PaperSource, arxivId: String?, title: Paragraph, authors: [String], abstract: Paragraph?,
                sections: [Section], inlineMath: [String: String], meta: PaperMeta) {
        self.id = id
        self.source = source
        self.arxivId = arxivId
        self.title = title
        self.authors = authors
        self.abstract = abstract
        self.sections = sections
        self.inlineMath = inlineMath
        self.meta = meta
    }

    /// All translatable paragraphs in reading order: title, abstract, then each section's heading and blocks.
    public func translatableParagraphs() -> [Paragraph] {
        var out: [Paragraph] = [title]
        if let abstract { out.append(abstract) }
        for section in sections {
            if let heading = section.heading { out.append(heading) }
            for block in section.blocks { out.append(contentsOf: block.paragraphs) }
        }
        return out
    }

    public func paragraph(id: String) -> Paragraph? {
        translatableParagraphs().first { $0.id == id }
    }

    /// Replaces the body block that IS the given paragraph (e.g. turn a caption paragraph into a figure).
    public mutating func replaceBlock(paragraphID: String, with block: Block) -> Bool {
        for si in sections.indices {
            for bi in sections[si].blocks.indices {
                if case .paragraph(let p) = sections[si].blocks[bi], p.id == paragraphID {
                    sections[si].blocks[bi] = block
                    return true
                }
            }
        }
        return false
    }

    /// Swaps a paragraph (matched by id) wherever it lives. Returns false if the id is unknown.
    public mutating func replaceParagraph(_ updated: Paragraph) -> Bool {
        let id = updated.id
        if title.id == id { title = updated; return true }
        if abstract?.id == id { abstract = updated; return true }
        for si in sections.indices {
            if sections[si].heading?.id == id { sections[si].heading = updated; return true }
            for bi in sections[si].blocks.indices {
                switch sections[si].blocks[bi] {
                case .paragraph(let p) where p.id == id:
                    sections[si].blocks[bi] = .paragraph(updated); return true
                case .figure(var f) where f.caption?.id == id:
                    f.caption = updated; sections[si].blocks[bi] = .figure(f); return true
                case .table(var t) where t.caption?.id == id:
                    t.caption = updated; sections[si].blocks[bi] = .table(t); return true
                case .list(var l):
                    if let ii = l.items.firstIndex(where: { $0.id == id }) {
                        l.items[ii] = updated; sections[si].blocks[bi] = .list(l); return true
                    }
                default: break
                }
            }
        }
        return false
    }

    public var stats: PaperStats {
        var s = PaperStats()
        s.sections = sections.count
        for section in sections {
            for block in section.blocks {
                switch block {
                case .paragraph: s.paragraphs += 1
                case .equation: s.equations += 1
                case .figure: s.figures += 1
                case .table: s.tables += 1
                case .list(let l): s.lists += 1; s.listItems += l.items.count
                case .code: s.codeBlocks += 1
                }
            }
        }
        let all = translatableParagraphs()
        s.translatableParagraphs = all.count
        s.sentences = all.reduce(0) { $0 + $1.sentences.count }
        s.inlineMath = inlineMath.count
        return s
    }
}

public struct PaperStats: Hashable, Sendable, CustomStringConvertible {
    public var sections = 0
    public var paragraphs = 0
    public var equations = 0
    public var figures = 0
    public var tables = 0
    public var lists = 0
    public var listItems = 0
    public var codeBlocks = 0
    public var translatableParagraphs = 0
    public var sentences = 0
    public var inlineMath = 0

    public init() {}

    public var description: String {
        """
        sections: \(sections)
        body paragraphs: \(paragraphs)
        equations: \(equations)
        figures: \(figures)
        tables: \(tables)
        lists: \(lists) (\(listItems) items)
        code blocks: \(codeBlocks)
        translatable paragraphs: \(translatableParagraphs)
        sentences: \(sentences)
        inline math: \(inlineMath)
        """
    }
}
