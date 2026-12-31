import Foundation

public extension PaperDocument {
    /// What the figure viewer needs and no more: the figures whose pictures are there, with their captions,
    /// the captions' translations and the formulas.
    func figuresOnly(in directory: URL) -> PaperDocument {
        let figures = paper.figures.compactMap { f -> Figure? in
            var f = f
            f.images.removeAll { f.svg?[$0] == nil && !FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
            return f.images.isEmpty ? nil : f
        }
        let captions = Set(figures.compactMap { $0.caption?.id })
        var out = self
        out.paper.abstract = nil
        out.paper.sections = [Section(id: "figures", level: 1, blocks: figures.map(Block.figure))]
        out.translation.paragraphs = translation.paragraphs.filter { captions.contains($0.key) }
        return out
    }
}

public extension Paper {
    /// Name for a file made from a picture, without the ending: "<title> - Figure 3-2" (second picture of Figure 3).
    func pictureName(figure id: String, path: String) -> String {
        guard let n = figures.firstIndex(where: { $0.id == id }) else { return title.text }
        let f = figures[n]
        var name = f.label ?? L("Figure \(n + 1)")
        if f.images.count > 1, let i = f.images.firstIndex(of: path) { name += "-\(i + 1)" }
        // Formulas have no plain form here, and "/" and ":" cannot be in a file name.
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "⟦[^⟧]*⟧|[/:\\n]", with: " ", options: .regularExpression)
                .replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        return clean(String(clean(title.text).prefix(60))) + " - " + clean(name)
    }
}

/// A picture of a web page as the page script lists it.
public struct PagePicture: Decodable, Sendable {
    /// The caption as it is shown now, and its original sentences ("" while it is not translated).
    public var shown: String
    public var source: String
    /// "w1" -> LaTeX, for "⟦w1⟧" in `shown`.
    public var math: [String: String]
    /// Addresses of the picture files (of a data: address only the beginning). Empty: drawn in the page.
    public var files: [String]
    /// The text right before it, and the words in it. Only for a video.
    public var after: String?
    public var words: String?

    public func fileName(_ number: Int, _ file: Int) -> String {
        guard files.indices.contains(file) else { return "web\(number).pdf" }
        return "web\(number)-\(file + 1)." + Self.ending(files[file])
    }

    static func ending(_ address: String) -> String {
        let known = ["png", "jpg", "jpeg", "gif", "webp", "avif", "svg"]
        if address.hasPrefix("data:") {
            let kind = address.dropFirst(5).prefix { $0 != ";" && $0 != "," }.replacingOccurrences(of: "image/", with: "").replacingOccurrences(of: "+xml", with: "")
            return known.contains(kind) ? kind : "png"
        }
        let ending = URL(string: address)?.pathExtension.lowercased() ?? ""
        return known.contains(ending) ? ending : "png"
    }

    /// "Figure 10: ..." written into the drawing itself.
    var ownCaption: String? { words?.firstMatch(of: #/(?:^|\s)((?:Figure|Fig\.)\s?\d+\s?:\s?\S.*)$/#).map { String($0.output.1) } }

    /// "Figure 3" when the caption begins with it, also in the languages papers are translated into.
    public static func label(of caption: String) -> String? {
        guard let r = caption.range(of: "^\\s*(Figure|Figura|Fig\\.?|그림|図|图|圖|Abbildung|Abb\\.?)\\s*(\\d+|[A-Z]\\.?\\d+)(?=[\\s.:：|]|$)", options: [.regularExpression, .caseInsensitive]) else { return nil }
        let number = caption[r].split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        return "Figure " + (number.range(of: "[A-Z]?\\.?\\d+$", options: .regularExpression).map { String(number[$0]) } ?? number)
    }
}

public extension PaperDocument {
    /// What the viewer needs for the pictures of a web page. `translated`: the page shows the translation.
    func pictures(of page: [PagePicture], translated: Bool) -> PaperDocument {
        var figures: [Figure] = [], done: [String: TranslatedParagraph] = [:], math: [String: String] = [:]
        for (i, p) in page.enumerated() {
            let id = "caption\(i + 1)"
            // The same "w1" comes back in every caption.
            var shown = p.shown
            for (key, latex) in p.math {
                math["\(id)-\(key)"] = latex
                shown = shown.replacingOccurrences(of: "⟦\(key)⟧", with: "⟦\(id)-\(key)⟧")
            }
            let hasBoth = translated && !p.source.isEmpty && p.source != p.shown
            let original = hasBoth ? p.source : shown
            let caption = original.isEmpty ? nil : Paragraph(id: id, sentences: [Sentence(id: "\(id)-s1", text: original)])
            if hasBoth {
                done[id] = TranslatedParagraph(paragraphId: id, sourceHash: "", status: .done, alignment: .paragraph,
                                               sentences: [TranslatedSentence(src: ["\(id)-s1"], ko: shown)], provider: "", model: nil, promptVersion: "")
            }
            figures.append(Figure(id: "web\(i + 1)", images: (0..<max(1, p.files.count)).map { p.fileName(i + 1, $0) }, caption: caption,
                                  label: PagePicture.label(of: p.source) ?? PagePicture.label(of: p.shown)))
        }
        return only(figures, translations: done, math: math)
    }

    /// The same for the figures of a layout PDF.
    func pictures(of figures: [LayoutFigure]) -> PaperDocument {
        let paragraphs = Dictionary(paper.translatableParagraphs().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let made = figures.map { Figure(id: $0.id, images: [$0.path], caption: paragraphs[$0.captionID], label: $0.label) }
        let captions = Set(figures.map(\.captionID))
        return only(made, translations: translation.paragraphs.filter { captions.contains($0.key) }, math: paper.inlineMath)
    }

    private func only(_ figures: [Figure], translations: [String: TranslatedParagraph], math: [String: String]) -> PaperDocument {
        var out = self
        out.paper.abstract = nil
        out.paper.sections = [Section(id: "figures", level: 1, blocks: figures.map(Block.figure))]
        out.paper.inlineMath = math
        out.translation.paragraphs = translations
        return out
    }
}
