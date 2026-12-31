import Foundation

/// A PDF read again by a newer version of the app, which finds other paragraphs in it. Every paragraph whose text is the same keeps
/// what was made of it, its translation and its repaired formulas, though its number may be another one.
enum LayoutReread {
    static func keep(_ old: PaperDocument, _ oldLayout: LayoutModel?, in paper: Paper, _ layout: LayoutModel) -> PaperDocument {
        // The text as it stands in the PDF: in the paper, repaired formulas have changed it.
        func texts(_ paper: Paper, _ layout: LayoutModel?) -> [(id: String, text: String)] {
            let blocks = Dictionary((layout?.blocks ?? []).map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
            let units = Dictionary((layout?.units ?? []).map { ($0.paragraphID, PDFImporter.joinLines($0.blockIDs.compactMap { blocks[$0] })) }, uniquingKeysWith: { a, _ in a })
            return paper.translatableParagraphs().map { ($0.id, (units[$0.id] ?? $0.text).filter { !$0.isWhitespace }) }
        }
        var places = Dictionary(grouping: texts(old.paper, oldLayout), by: \.text).mapValues { $0.map(\.id) }
        var out = PaperDocument(paper: paper, translation: Translation(targetLanguage: old.translation.targetLanguage))
        let repaired = Set(old.paper.meta.restoredMath ?? [])
        for (id, text) in texts(paper, layout) {
            guard let from = places[text]?.first, var paragraph = old.paper.paragraph(id: from) else { continue }
            if places[text]!.count > 1 { places[text]!.removeFirst() }   // the same words again ("Results"): in turn
            func moved(_ sentence: String) -> String { sentence.hasPrefix(from + "-") ? id + sentence.dropFirst(from.count) : sentence }

            if repaired.contains(from) {
                paragraph.id = id
                paragraph.sentences = paragraph.sentences.map { Sentence(id: moved($0.id), text: $0.text) }
                paragraph.sourceId = paper.paragraph(id: id)?.sourceId
                guard out.paper.replaceParagraph(paragraph) else { continue }
                for math in MathPlaceholder.ids(in: paragraph.text) { out.paper.inlineMath[math] = old.paper.inlineMath[math] }
                out.paper.meta.restoredMath = (out.paper.meta.restoredMath ?? []) + [id]
            }
            guard let now = out.paper.paragraph(id: id), var t = old.translation.paragraphs[from], t.status == .done, t.sourceHash == Hashing.sha256(paragraph.text) else { continue }
            t.paragraphId = id
            t.sourceHash = Hashing.sha256(now.text)
            t.sentences = t.sentences.map { TranslatedSentence(src: $0.src.map(moved), ko: $0.ko) }
            if Set(t.sentences.flatMap(\.src)).isSubset(of: now.sentences.map(\.id)) { out.translation.paragraphs[id] = t }
        }
        return out
    }
}
