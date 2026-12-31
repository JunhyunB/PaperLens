import Foundation

/// Sentences that a page cuts in two. The rest of one stands in the next column or on the next page, often after a caption or a
/// footnote, or right below but further to the right, as in a list. Each half would be translated by itself.
struct LayoutSentences {
    private let blocks: [LayoutBlock]
    private let columns: [Int: [CGRect]]
    /// Words that the paper writes in small letters. With a capital they begin a sentence: "The", and not "ImageNet".
    private let vocabulary: Set<String>
    /// Lines that come back on every page ("Published as a conference paper at ..."). The text goes on after them.
    private let runningHeads: Set<String>
    /// Where the text of a column ends on the right.
    private var edges: [String: CGFloat] = [:]
    private let place: [String: Int]

    /// Joins the units that hold the two halves of a sentence.
    static func joined(_ units: [LayoutUnit], blocks: inout [LayoutBlock], columns: [Int: [CGRect]]) -> [LayoutUnit] {
        let paper = LayoutSentences(blocks: blocks, columns: columns)
        let byID = Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) })
        var out: [[LayoutBlock]] = []
        var open: [Int] = []   // text that has not ended yet, one for every size of letters: a footnote does not end the text above it
        for unit in units {
            var new = unit.blockIDs.compactMap { byID[$0] }
            while let head = new.first, paper.runningHeads.contains(head.text) { out.append([head]); new.removeFirst() }
            guard let first = new.first else { continue }
            var target = out.indices.suffix(12).last { paper.isNextLine(first, after: out[$0].last!) }
            if target == nil, first.role == .body, let i = open.last(where: { abs(out[$0].last!.fontSize - first.fontSize) <= 0.9 }),
               paper.isRest(first, of: out[i]) { target = i }
            if let i = target {
                // A heading does not run on for lines: it was the first line of an item ("2. Does the model learn ...").
                if let a = out[i].last, a.role == .heading, first.role == .body, first.lines.count > 2 { blocks[paper.place[a.id]!].role = .body; blocks[paper.place[a.id]!].bold = first.bold }
                out[i] += new
            } else {
                out.append(new)
            }
            guard first.role == .body || target != nil else { continue }
            let i = target ?? out.count - 1, last = out[i].last!
            open.removeAll { $0 == i || abs(out[$0].last!.fontSize - last.fontSize) <= 0.9 }
            if last.role == .body, !Self.endsSentence(last.text) { open.append(i) }
        }
        // The first line of an item can stand in the middle of its column by chance. The other lines tell.
        for unit in out where unit[0].centered && unit.contains(where: { !$0.centered }) { blocks[paper.place[unit[0].id]!].centered = false }
        return out.enumerated().map { LayoutUnit(paragraphID: "p\($0.offset + 1)", blockIDs: $0.element.map(\.id)) }
    }

    private init(blocks: [LayoutBlock], columns: [Int: [CGRect]]) {
        self.blocks = blocks
        self.columns = columns
        place = Dictionary(uniqueKeysWithValues: blocks.enumerated().map { ($0.element.id, $0.offset) })
        vocabulary = Set(blocks.flatMap { Self.words($0.text) }.filter { $0.allSatisfy { !$0.isUppercase } }.map(String.init))
        runningHeads = Set(Dictionary(grouping: blocks.filter { $0.lines.count == 1 }, by: \.text).filter { Set($0.value.map(\.page)).count >= 3 }.keys)
        let text = blocks.filter { $0.translate && $0.role == .body }
        for (key, group) in Dictionary(grouping: text, by: { key($0) }) {
            let ends = group.flatMap { b in Self.rows(b).filter { $0.words >= 4 }.map(\.rect.maxX) }.sorted()
            if !ends.isEmpty { edges[key] = ends[ends.count * 3 / 4] }
        }
    }

    // MARK: - Where the rest stands

    /// Whether the text goes on right below, on the next line. What begins further to the right than the line above begins a block of
    /// its own, and so does a line in letters of another size.
    private func isNextLine(_ b: LayoutBlock, after a: LayoutBlock) -> Bool {
        guard a.page == b.page, abs(a.fontSize - b.fontSize) <= 1.1, [.body, .heading, .caption].contains(a.role), b.role == .body || b.role == .heading && a.role != .caption,
              let last = Self.rows(a).last, let next = Self.rows(b).first else { return false }
        let size = max(a.fontSize, b.fontSize), down = Double(last.rect.midY - next.rect.midY)
        guard down > 0.5 * size, down < 1.6 * size,
              min(last.rect.maxX, next.rect.maxX) - max(last.rect.minX, next.rect.minX) > 0.5 * min(last.rect.width, next.rect.width),
              last.words >= 4 || last.letters >= 40, !Self.endsSentence(a.text), !Self.beginsItem(b.text, after: a.text), !Self.isIndented(b) else { return false }
        // The paragraph under a heading.
        if a.role == .heading, b.role == .body, !LayoutExtractor.startsLowercase(b.text), !Self.mustGoOn(a.text), Self.rows(b).count > 2 || b.text.hasSuffix(".") { return false }
        return isFull(a, before: b)
    }

    /// Whether the text goes on in another column or on another page.
    private func isRest(_ b: LayoutBlock, of unit: [LayoutBlock]) -> Bool {
        guard let a = unit.last, a.role == .body, (0...2).contains(b.page - a.page), !Self.endsSentence(a.text),
              unit.reduce(0, { $0 + $1.text.split(separator: " ").count }) >= 8, Self.isProse(a.text) else { return false }
        let from = column(a), to = column(b)
        if a.page == b.page {
            if from == to || from == nil || to == nil { guard b.rect.maxY <= a.rect.minY + 2 else { return false } } else if to! < from! { return false }
        }
        guard isFull(a, before: b) else { return false }
        if LayoutExtractor.startsLowercase(b.text) { return true }
        // With a capital it can be another paragraph just as well.
        guard a.page != b.page || from != to, !Self.beginsItem(b.text, after: a.text), !Self.matches(Self.caption, b.text), !Self.isIndented(b), Self.isProse(b.text), Self.mustGoOn(a.text) else { return false }
        if let word = b.text.split(separator: " ").first, word.first!.isNumber == false, let bare = Self.words(String(word)).first, vocabulary.contains(bare.lowercased()) { return false }
        return !blocks[(place[a.id]! + 1)..<max(place[a.id]! + 1, place[b.id]!)].contains { $0.role == .math }
    }

    /// Whether the first word of the next block had no room at the end of this one.
    private func isFull(_ a: LayoutBlock, before b: LayoutBlock) -> Bool {
        let rows = Self.rows(a)
        guard !a.text.hasSuffix("-"), let last = rows.last, let line = b.lines.first else { return true }
        let right = rows.count > 2 ? rows.map(\.rect.maxX).max()! : max(edges[key(a)] ?? 0, rows[0].rect.maxX)
        let letters = (b.text.split(separator: " ").first?.count ?? 0) + 1
        return last.rect.maxX + CGFloat(letters) * line.rect.width / CGFloat(max(1, line.text.count)) > right - 1
    }

    /// The column of a block; nil when it lies across both.
    private func column(_ b: LayoutBlock) -> Int? {
        guard let columns = columns[b.page], columns.count > 1 else { return 0 }
        if b.rect.width > 0.6 * (columns.last!.maxX - columns[0].minX) { return nil }
        return b.rect.midX < columns[0].maxX ? 0 : 1
    }

    private func key(_ b: LayoutBlock) -> String { "\(b.page) \(column(b) ?? -1)" }

    // MARK: - What the words tell

    private static let sentenceEnd = try! NSRegularExpression(pattern: "[.?!:;][\"”’'»)\\]]*\\s?[\\d,*†‡§]{0,5}$")
    private static let bullet = try! NSRegularExpression(pattern: "^([•◦▪■□●○◆⋆➤►▶✓✔✗✘|*∗†‡§]|[–—-]\\s+[A-Z“\"])")
    private static let number = try! NSRegularExpression(pattern: "^(\\(?([a-zA-Z]|[ivxIVX]{1,4}|\\d{1,3})[.)]\\s|\\d{1,2}[A-Z][a-z]|[A-Z](\\.\\d+)+\\.?\\s|\\d+(\\.\\d+)+\\.?\\s+[A-Z])")
    private static let caption = try! NSRegularExpression(pattern: "^(Figure|Fig\\.|Table|Algorithm|Listing)\\s*[A-Z]?[\\d.]*\\d\\s*([.:|]|[A-Z])")
    /// Words after which no sentence ends.
    private static let openWords = Set("""
        a an the of in on at to for from with by and or nor but than that which who whose as is are was were be been being has have had can could will would may might must should \
        such its their our his her this these those both each every any all between into over under about via per not no if when while where whether because since although et vs \
        figure table section equation appendix algorithm theorem
        """.split(separator: " ").map(String.init))

    /// A full stop, also with a quotation mark or the number of a footnote after it.
    static func endsSentence(_ text: String) -> Bool { matches(sentenceEnd, text) }
    /// An item of a list, a numbered heading, a footnote ("3We have ..."): not "shown in Figure" and then "3. The rest".
    static func beginsItem(_ text: String, after before: String) -> Bool { matches(bullet, text) || matches(number, text) && !endsWithOpenWord(before) }

    static func mustGoOn(_ text: String) -> Bool {
        endsWithOpenWord(text) || text.last.map { ",(–—".contains($0) } ?? false || text.filter { $0 == "(" }.count > text.filter { $0 == ")" }.count
    }

    private static func endsWithOpenWord(_ text: String) -> Bool {
        text.split(separator: " ").last.map { openWords.contains($0.trimmingCharacters(in: CharacterSet(charactersIn: "(“\"")).lowercased()) } ?? false
    }

    /// Running text is mostly in small letters, unlike names and labels.
    static func isProse(_ text: String) -> Bool {
        let words = words(text).filter { $0.dropFirst().contains(where: \.isLowercase) }
        return !words.isEmpty && 2 * words.filter { $0.first!.isLowercase }.count >= words.count
    }

    private static func words(_ text: String) -> [Substring] {
        text.split { !($0.isLetter || "-’'".contains($0)) }.filter { $0.contains(where: \.isLetter) }
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    // MARK: - Rows

    private struct Row { var rect: CGRect, words: Int, letters: Int }

    private static func rows(_ b: LayoutBlock) -> [Row] {
        var out: [Row] = []
        for l in b.lines {
            let words = l.text.split(separator: " ").count
            if let last = out.last, l.rect.midY >= last.rect.minY - 1, l.rect.midY <= last.rect.maxY + 1 {
                out[out.count - 1] = Row(rect: last.rect.union(l.rect), words: last.words + words, letters: last.letters + l.text.count)
            } else {
                out.append(Row(rect: l.rect, words: words, letters: l.text.count))
            }
        }
        return out
    }

    /// The first line of a new paragraph.
    private static func isIndented(_ b: LayoutBlock) -> Bool {
        let rows = rows(b)
        return rows.count > 1 && rows[0].rect.minX - rows[1].rect.minX > 6
    }
}
