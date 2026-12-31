import Foundation
import CoreGraphics

// Layout-preserving mode: the original PDF's text geometry (blocks of lines) is kept, each block
// group becomes a translation unit, and the translated PDF is drawn by filling the same rectangles
// with Korean. All rectangles are in PDFKit page space (origin bottom-left, mediaBox).

/// A rectangle on a page.
public struct PageRect: Codable, Hashable, Sendable {
    public var page: Int
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(page: Int, rect: CGRect) {
        self.page = page
        x = Double(rect.minX); y = Double(rect.minY); w = Double(rect.width); h = Double(rect.height)
    }

    public var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }

    public func contains(_ point: CGPoint, tolerance: CGFloat = 1) -> Bool {
        rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
    }
}

/// One text line of the original PDF.
public struct LayoutLine: Codable, Hashable, Sendable {
    public var rect: CGRect
    public var text: String
    /// UTF-16 range of this line in `PDFPage.string` (location -1 when it could not be located).
    public var location: Int
    public var length: Int
    public var fontSize: Double
    public var bold: Bool

    public init(rect: CGRect, text: String, location: Int, length: Int, fontSize: Double, bold: Bool) {
        self.rect = rect; self.text = text; self.location = location; self.length = length
        self.fontSize = fontSize; self.bold = bold
    }
}

/// Consecutive lines that belong together visually (a paragraph fragment, a heading, a caption, a
/// table row group, an equation...).
public struct LayoutBlock: Codable, Hashable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case body, heading, caption, reference, table, math, meta
        /// Text inside a figure or table region (labels, legends, cells): left untouched.
        case figure
    }

    public var id: String
    public var page: Int
    public var rect: CGRect
    public var lines: [LayoutLine]
    public var role: Role
    /// False for blocks left untouched in the translated PDF (tables, equations, references, stamps).
    public var translate: Bool
    public var fontSize: Double
    /// Baseline-to-baseline distance of the original lines.
    public var linePitch: Double
    public var centered: Bool
    public var bold: Bool
    /// Lines joined into one string (hyphenated line breaks repaired).
    public var text: String
    /// A paragraph that flows around something has a block for the lines beside it and others for the long ones: the id of the first.
    public var flow: String?

    public init(id: String, page: Int, rect: CGRect, lines: [LayoutLine], role: Role, translate: Bool,
                fontSize: Double, linePitch: Double, centered: Bool, bold: Bool, text: String) {
        self.id = id; self.page = page; self.rect = rect; self.lines = lines; self.role = role
        self.translate = translate; self.fontSize = fontSize; self.linePitch = linePitch
        self.centered = centered; self.bold = bold; self.text = text
    }

    public var pageRect: PageRect { PageRect(page: page, rect: rect) }
}

/// A translation unit: one paragraph of the Paper, flowing through one or more blocks
/// (a paragraph that continues in the next column or page).
public struct LayoutUnit: Codable, Hashable, Sendable {
    public var paragraphID: String
    public var blockIDs: [String]

    public init(paragraphID: String, blockIDs: [String]) {
        self.paragraphID = paragraphID
        self.blockIDs = blockIDs
    }
}

public struct LayoutPage: Codable, Hashable, Sendable {
    public var index: Int
    public var width: Double
    public var height: Double

    public init(index: Int, width: Double, height: Double) {
        self.index = index; self.width = width; self.height = height
    }
}

/// `layout.json` next to translation.json.
public struct LayoutModel: Codable, Hashable, Sendable {
    public static let version = "layout-1"
    public static let fileName = "layout.json"

    public var version: String
    public var pages: [LayoutPage]
    public var blocks: [LayoutBlock]
    public var units: [LayoutUnit]

    public init(version: String = LayoutModel.version, pages: [LayoutPage], blocks: [LayoutBlock], units: [LayoutUnit]) {
        self.version = version; self.pages = pages; self.blocks = blocks; self.units = units
    }

    public static func load(from directory: URL) throws -> LayoutModel {
        let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
        return try JSONCoding.decoder.decode(LayoutModel.self, from: data)
    }

    public static func exists(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(fileName).path)
    }

    public func save(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONCoding.encoder.encode(self)
        try data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public func block(id: String) -> LayoutBlock? { blocks.first { $0.id == id } }

    public func unit(for paragraphID: String) -> LayoutUnit? { units.first { $0.paragraphID == paragraphID } }

    public func blocks(of unit: LayoutUnit) -> [LayoutBlock] {
        let byID = Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) })
        return unit.blockIDs.compactMap { byID[$0] }
    }
}

// MARK: - Render index (`layout-index.json`)

/// Where every sentence sits in the original PDF and in the translated PDF, so a click on either
/// side can highlight the other.
public struct LayoutRenderIndex: Codable, Hashable, Sendable {
    public static let fileName = "layout-index.json"

    /// A source sentence of the paper and its rectangles in the original PDF.
    public struct Source: Codable, Hashable, Sendable {
        public var id: String
        public var paragraphID: String
        public var rects: [PageRect]
        /// True when the sentence text could not be located and the whole unit is used instead.
        public var approximate: Bool

        public init(id: String, paragraphID: String, rects: [PageRect], approximate: Bool) {
            self.id = id; self.paragraphID = paragraphID; self.rects = rects; self.approximate = approximate
        }
    }

    /// One translated sentence (`TranslatedParagraph.sentences[index]`) and its rectangles in the translated PDF.
    public struct Target: Codable, Hashable, Sendable {
        public var paragraphID: String
        public var index: Int
        public var src: [String]
        public var rects: [PageRect]
        /// What is drawn in each rectangle (see LayoutWords.swift). nil in PDFs from before 0.0.6.
        public var lines: [Line]?

        public init(paragraphID: String, index: Int, src: [String], rects: [PageRect], lines: [Line]? = nil) {
            self.paragraphID = paragraphID; self.index = index; self.src = src; self.rects = rects; self.lines = lines
        }
    }

    /// The characters of a line and where each begins on the page, plus the end of the last one.
    public struct Line: Codable, Hashable, Sendable {
        public var text: String
        public var x: [Double]

        public init(text: String, x: [Double]) { self.text = text; self.x = x }
    }

    public struct UnitInfo: Codable, Hashable, Sendable {
        public var rects: [PageRect]
        public var scale: Double
        public var overflow: Bool

        public init(rects: [PageRect], scale: Double, overflow: Bool) {
            self.rects = rects; self.scale = scale; self.overflow = overflow
        }
    }

    public var version: String
    public var renderedAt: Date
    /// Identifies the translation state the PDF was rendered from (see `PaperDocument.translationStamp`).
    public var translationStamp: String
    public var sources: [Source]
    public var targets: [Target]
    /// Keyed by paragraph id: block rectangles and how far the Korean had to shrink.
    public var units: [String: UnitInfo]

    public init(version: String, renderedAt: Date = Date(), translationStamp: String,
                sources: [Source], targets: [Target], units: [String: UnitInfo]) {
        self.version = version; self.renderedAt = renderedAt; self.translationStamp = translationStamp
        self.sources = sources; self.targets = targets; self.units = units
    }

    public static func load(from directory: URL) throws -> LayoutRenderIndex {
        let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
        return try JSONCoding.decoder.decode(LayoutRenderIndex.self, from: data)
    }

    public func save(to directory: URL) throws {
        let data = try JSONCoding.encoder.encode(self)
        try data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    // MARK: Hit testing

    public func target(at point: CGPoint, page: Int) -> Target? {
        targets.first { t in t.rects.contains { $0.page == page && $0.contains(point) } }
    }

    public func source(at point: CGPoint, page: Int) -> Source? {
        // Exact sentence rectangles first, then approximate (whole-unit) ones.
        sources.first { s in !s.approximate && s.rects.contains { $0.page == page && $0.contains(point) } }
            ?? sources.first { s in s.approximate && s.rects.contains { $0.page == page && $0.contains(point) } }
    }

    /// Source sentence ids covered by a translated sentence, expanded through n:m groups
    /// (a translated sentence with no ids maps to the whole paragraph).
    public func sourceIDs(for target: Target) -> [String] {
        let siblings = targets.filter { $0.paragraphID == target.paragraphID }
        if target.src.isEmpty { return sources.filter { $0.paragraphID == target.paragraphID }.map(\.id) }
        var ids = Set(target.src)
        var changed = true
        while changed {
            changed = false
            for t in siblings where !ids.isDisjoint(with: t.src) && !ids.isSuperset(of: t.src) {
                ids.formUnion(t.src); changed = true
            }
        }
        return sources.filter { $0.paragraphID == target.paragraphID && ids.contains($0.id) }.map(\.id)
    }

    /// Translated sentences that cover a source sentence (all of the paragraph when alignment is paragraph-level).
    public func targets(forSourceID id: String, paragraphID: String) -> [Target] {
        let siblings = targets.filter { $0.paragraphID == paragraphID }
        let direct = siblings.filter { $0.src.contains(id) }
        if direct.isEmpty { return siblings.filter { $0.src.isEmpty } }
        var ids = Set(direct.flatMap(\.src))
        var changed = true
        while changed {
            changed = false
            for t in siblings where !ids.isDisjoint(with: t.src) && !ids.isSuperset(of: t.src) {
                ids.formUnion(t.src); changed = true
            }
        }
        return siblings.filter { !$0.src.isEmpty && !ids.isDisjoint(with: $0.src) }
    }
}

extension PaperDocument {
    /// Changes whenever a translated paragraph changes; the render index stores it to detect staleness.
    public var translationStamp: String {
        let parts = translation.paragraphs.values
            .filter { $0.status == .done }
            .map { "\($0.paragraphId)|\($0.sourceHash)|\($0.text)" }
            .sorted()
        return Hashing.sha256(parts.joined(separator: "\n") + "\n" + paper.inlineMath.count.description)
    }
}
