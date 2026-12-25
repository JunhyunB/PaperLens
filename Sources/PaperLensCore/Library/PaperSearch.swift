import Foundation

/// What was typed into the library's search field, ready to compare. Words may stand in any order.
public struct SearchQuery: Hashable, Sendable {
    struct Word: Hashable, Sendable {
        var bytes: [UInt8]
        /// Up to three Latin letters or digits count at the start of a word only: "cho" is not in "psychology".
        var atStart: Bool

        init(_ bytes: [UInt8]) {
            self.bytes = bytes
            atStart = bytes.count <= 3 && bytes.allSatisfy(SearchBytes.isLatin)
        }
    }

    let words: [Word]
    /// The last word by keystrokes, when it ends in Hangul: "언런" on the way to "언러닝" is no part of that
    /// word as written, but it is the start of it as typed.
    let lastTyped: Word?

    /// nil while there is nothing to look for yet: blank, the first consonant of a Korean word, or one Latin
    /// letter, which is in every text.
    public init?(_ text: String) {
        let parts = text.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.contains(where: { $0.unicodeScalars.contains { !SearchFolder.isJamo($0) } }) else { return nil }
        var folder = SearchFolder()
        words = parts.map { folder.fold($0) }.filter { !$0.isEmpty }.map(Word.init)
        guard !words.isEmpty, let last = parts.last, let end = last.unicodeScalars.last else { return nil }
        lastTyped = SearchFolder.isHangul(end) ? Word(folder.fold(last, typed: true)) : nil
        if words.count == 1, words[0].bytes.count == 1 { return nil }
    }
}

/// Text in the form it is compared in: lower case, without accents, with plain quotes and dashes.
struct SearchFolder {
    private var known: [UInt32: [UInt8]] = [:]

    static func isJamo(_ s: Unicode.Scalar) -> Bool { (0x3131...0x318E).contains(s.value) || (0x1100...0x11FF).contains(s.value) }
    static func isHangul(_ s: Unicode.Scalar) -> Bool { (0xAC00...0xD7A3).contains(s.value) || isJamo(s) }

    /// `typed` writes Hangul as the keys that make it: 언 = ㅇㅓㄴ.
    mutating func fold(_ text: String, typed: Bool = false) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count * (typed ? 2 : 1))
        for s in text.unicodeScalars { append(s, typed: typed, to: &out) }
        return out
    }

    mutating func append(_ s: Unicode.Scalar, typed: Bool, to out: inout [UInt8]) {
        let v = s.value
        if v < 0x80 {
            out.append(v >= 65 && v <= 90 ? UInt8(v + 32) : UInt8(v))
        } else if v >= 0xAC00, v <= 0xD7A3, typed {
            let i = Int(v - 0xAC00)
            out.append(contentsOf: Self.initials[i / 588])
            out.append(contentsOf: Self.vowels[i % 588 / 28])
            out.append(contentsOf: Self.finals[i % 28])
        } else if (v >= 0x3000 && v < 0xF900) {
            out.append(contentsOf: UTF8.encode(s)!)
        } else {
            if known[v] == nil { known[v] = Self.plain(s) }
            out.append(contentsOf: known[v]!)
        }
    }

    private static func plain(_ s: Unicode.Scalar) -> [UInt8] {
        switch s.value {
        case 0x2018, 0x2019, 0x2032: return [39]
        case 0x201C, 0x201D: return [34]
        case 0x2010...0x2015, 0x2212: return [45]
        case 0x00AD, 0x200B...0x200D, 0xFEFF: return []
        default:
            let parts = String(s).decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars
            return parts.filter { $0.properties.generalCategory != .nonspacingMark }.flatMap { Array(UTF8.encode($0)!) }
        }
    }

    private static func keys(_ list: String) -> [[UInt8]] {
        list.split(separator: " ", omittingEmptySubsequences: false).map { Array($0.utf8) }
    }
    private static let initials = keys("ㄱ ㄲ ㄴ ㄷ ㄸ ㄹ ㅁ ㅂ ㅃ ㅅ ㅆ ㅇ ㅈ ㅉ ㅊ ㅋ ㅌ ㅍ ㅎ")
    private static let vowels = keys("ㅏ ㅐ ㅑ ㅒ ㅓ ㅔ ㅕ ㅖ ㅗ ㅗㅏ ㅗㅐ ㅗㅣ ㅛ ㅜ ㅜㅓ ㅜㅔ ㅜㅣ ㅠ ㅡ ㅡㅣ ㅣ")
    private static let finals = keys(" ㄱ ㄲ ㄱㅅ ㄴ ㄴㅈ ㄴㅎ ㄷ ㄹ ㄹㄱ ㄹㅁ ㄹㅂ ㄹㅅ ㄹㅌ ㄹㅍ ㄹㅎ ㅁ ㅂ ㅂㅅ ㅅ ㅆ ㅇ ㅈ ㅊ ㅋ ㅌ ㅍ ㅎ")
}

/// One paper of the library as the search sees it.
public struct SearchPaper: Sendable {
    public var id: String
    public var title: String
    public var folder: String?
    public var document: PaperDocument?
    public var notes: PaperNotes

    public init(id: String, title: String, folder: String? = nil, document: PaperDocument?, notes: PaperNotes = PaperNotes()) {
        self.id = id; self.title = title; self.folder = folder; self.document = document; self.notes = notes
    }
}

/// A piece of shown text; `marked` pieces are what was searched for.
public struct SearchPart: Hashable, Sendable {
    public var text: String
    public var marked: Bool
}

/// A place inside a paper: a paragraph, a memo or a question.
public struct SearchHit: Hashable, Identifiable, Sendable {
    public enum Place: Hashable, Sendable { case text, memo, question }

    public var id: String
    public var place: Place
    /// The memo or the conversation.
    public var noteID: String?
    public var paragraphID: String?
    public var sentenceIDs: [String] = []
    /// The sentence it was found in, translated when the word is in the translation.
    public var text: String
}

public struct SearchMatch: Hashable, Identifiable, Sendable {
    /// The paper.
    public var id: String
    public var title: String
    public var folder: String?
    /// Found by name: the translated title, the authors or the number, when the title itself does not show why.
    public var reason: String?
    /// Found by content: every place, in reading order.
    public var hits: [SearchHit] = []
}

public struct SearchResults: Sendable {
    public var query: SearchQuery
    public var papers: [SearchMatch]
    /// Nothing contained the words as written; the last one was compared by keystrokes.
    var typed: Bool

    /// Marks the words in a text. `lead` cuts a long beginning, so the first mark is near the front.
    public func parts(_ text: String, lead: Int? = nil) -> [SearchPart] {
        let scalars = Array(text.precomposedStringWithCanonicalMapping.unicodeScalars)
        var folder = SearchFolder()
        var spans: [Range<Int>] = []
        for (i, word) in query.words.enumerated() {
            let byKeys = typed && i == query.words.count - 1
            let wanted = byKeys ? query.lastTyped ?? word : word
            var bytes: [UInt8] = [], owner: [Int] = []
            for (n, s) in scalars.enumerated() {
                folder.append(s, typed: byKeys, to: &bytes)
                while owner.count < bytes.count { owner.append(n) }
            }
            var from = 0
            while let at = SearchBytes.find(wanted, in: bytes, from: from) {
                from = at + wanted.bytes.count
                spans.append(owner[at]..<(owner[from - 1] + 1))
            }
        }
        spans.sort { $0.lowerBound < $1.lowerBound }
        var start = 0, out: [SearchPart] = []
        func add(_ range: Range<Int>, _ marked: Bool) {
            guard !range.isEmpty else { return }
            var s = String.UnicodeScalarView()
            s.append(contentsOf: scalars[range])
            out.append(SearchPart(text: String(s), marked: marked))
        }
        if let lead, let first = spans.first?.lowerBound, first > lead {
            start = first - lead
            // From the next word on.
            if let space = scalars[start..<first].firstIndex(where: { $0.properties.isWhitespace }) { start = space + 1 }
            out.append(SearchPart(text: "…", marked: false))
        }
        for span in spans where span.upperBound > start {
            let from = max(start, span.lowerBound)
            add(start..<from, false)
            add(from..<span.upperBound, true)
            start = span.upperBound
        }
        add(start..<scalars.count, false)
        return out
    }
}

enum SearchBytes {
    static func isLatin(_ b: UInt8) -> Bool { (b >= 97 && b <= 122) || (b >= 48 && b <= 57) }

    static func find(_ word: SearchQuery.Word, in hay: [UInt8], from: Int = 0) -> Int? {
        let needle = word.bytes
        guard !needle.isEmpty else { return nil }
        return hay.withUnsafeBytes { h in
            needle.withUnsafeBytes { n in
                var from = from
                while h.count - from >= n.count, let p = memmem(h.baseAddress! + from, h.count - from, n.baseAddress!, n.count) {
                    let at = UnsafeRawPointer(p) - h.baseAddress!
                    if !word.atStart || at == 0 || !isLatin(h[at - 1]) { return at }
                    from = at + 1
                }
                return nil
            }
        }
    }
}

/// Searches the whole library: text in both languages, memos and questions, or names. Keeps each paper's text ready
/// to compare and prepares it again only when the paper or its notes changed.
public actor PaperSearch {
    private struct Line: Sendable {
        var text: String
        var plain: [UInt8]
        var typed: [UInt8]

        init(_ text: String, _ folder: inout SearchFolder) {
            self.text = text.precomposedStringWithCanonicalMapping
            plain = folder.fold(self.text)
            typed = folder.fold(self.text, typed: true)
        }
    }

    /// Everything one hit stands for; the words may be spread over its lines.
    private struct Passage: Sendable {
        var hit: SearchHit
        var lines: [(ids: [String], line: Line)]
    }

    private struct Content: Sendable {
        var stamp: Stamp
        var translatedTitle: Line?
        var authors: Line?
        var number: Line?
        var passages: [Passage]
    }

    private struct Stamp: Hashable, Sendable {
        var fetchedAt: Date?
        var restored: Int
        var translated: Int
        var latest: Date?
        var notes: PaperNotes
    }

    private var contents: [String: Content] = [:]

    public init() {}

    /// Papers by what they say (text, memos, questions) and by their names (title, authors, arXiv number).
    public func find(_ query: SearchQuery, in papers: [SearchPaper]) async -> (content: SearchResults, names: SearchResults) {
        await prepare(papers)
        func results(_ look: (Words) -> [SearchMatch]) -> SearchResults {
            let written = look(Words(query: query, typed: false))
            guard written.isEmpty, query.lastTyped != nil, !Task.isCancelled else { return SearchResults(query: query, papers: written, typed: false) }
            return SearchResults(query: query, papers: look(Words(query: query, typed: true)), typed: true)
        }
        return (results { byContent($0, in: papers) }, results { byName($0, in: papers) })
    }

    private struct Words {
        let query: SearchQuery
        let typed: Bool
        var all: Range<Int> { query.words.indices }

        func at(_ i: Int, _ line: Line) -> Bool {
            typed && i == query.words.count - 1 ? SearchBytes.find(query.lastTyped ?? query.words[i], in: line.typed) != nil
                                                : SearchBytes.find(query.words[i], in: line.plain) != nil
        }
        func allIn(_ line: Line) -> Bool { all.allSatisfy { at($0, line) } }
    }

    private func byContent(_ words: Words, in papers: [SearchPaper]) -> [SearchMatch] {
        var found: [(noted: Bool, match: SearchMatch)] = []
        for paper in papers {
            if Task.isCancelled { return [] }
            var match = SearchMatch(id: paper.id, title: paper.title, folder: paper.folder)
            for p in contents[paper.id]?.passages ?? [] {
                guard words.all.allSatisfy({ i in p.lines.contains { words.at(i, $0.line) } }) else { continue }
                // The line with most of the words; the translation comes first where both have them.
                var best = p.lines[0], most = -1
                for l in p.lines {
                    let n = words.all.reduce(0) { $0 + (words.at($1, l.line) ? 1 : 0) }
                    if n > most { best = l; most = n }
                }
                var hit = p.hit
                hit.text = best.line.text
                if hit.place == .text { hit.sentenceIDs = best.ids }
                match.hits.append(hit)
            }
            if !match.hits.isEmpty { found.append((match.hits.contains { $0.place != .text }, match)) }
        }
        // One's own notes first, then the papers that say it most often.
        return found.enumerated().sorted { a, b in
            (a.element.noted ? 0 : 1, -a.element.match.hits.count, a.offset) < (b.element.noted ? 0 : 1, -b.element.match.hits.count, b.offset)
        }.map(\.element.match)
    }

    private func byName(_ words: Words, in papers: [SearchPaper]) -> [SearchMatch] {
        var folder = SearchFolder()
        var found: [(rank: Int, match: SearchMatch)] = []
        for paper in papers {
            let content = contents[paper.id], title = Line(paper.title, &folder)
            let others = [content?.translatedTitle, content?.authors, content?.number].compactMap { $0 }
            guard words.all.allSatisfy({ i in words.at(i, title) || others.contains { words.at(i, $0) } }) else { continue }
            var match = SearchMatch(id: paper.id, title: title.text, folder: paper.folder)
            let whole = others.first { words.allIn($0) }
            let rank = words.allIn(title) ? 0 : whole != nil ? 1 : 2
            if rank > 0 { match.reason = (whole ?? others.first { l in words.all.contains { !words.at($0, title) && words.at($0, l) } })?.text }
            found.append((rank, match))
        }
        return found.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.match)
    }

    // MARK: Preparing

    private func prepare(_ papers: [SearchPaper]) async {
        let stamps = papers.map(Self.stamp)
        let stale = papers.indices.filter { contents[papers[$0].id]?.stamp != stamps[$0] }
        if !stale.isEmpty {
            await withTaskGroup(of: (String, Content).self) { group in
                for i in stale { group.addTask { (papers[i].id, Self.content(of: papers[i], stamp: stamps[i])) } }
                for await (id, content) in group { contents[id] = content }
            }
        }
        if contents.count > papers.count {
            let there = Set(papers.map(\.id))
            contents = contents.filter { there.contains($0.key) }
        }
    }

    private static func stamp(_ p: SearchPaper) -> Stamp {
        let done = p.document?.translation.paragraphs
        return Stamp(fetchedAt: p.document?.paper.meta.fetchedAt, restored: p.document?.paper.meta.restoredMath?.count ?? 0,
                     translated: done?.count ?? 0, latest: done?.values.map(\.updatedAt).max(), notes: p.notes)
    }

    private static func content(of p: SearchPaper, stamp: Stamp) -> Content {
        var folder = SearchFolder()
        var out = Content(stamp: stamp, passages: [])
        for m in p.notes.memos {
            let lines = [m.text, m.question ?? ""].filter { !$0.isEmpty }.map { (ids: [String](), line: Line($0, &folder)) }
            guard !lines.isEmpty else { continue }
            out.passages.append(Passage(hit: SearchHit(id: "memo:" + m.id, place: .memo, noteID: m.id, paragraphID: m.anchor?.paragraphID,
                                                       sentenceIDs: m.anchor?.sentenceIDs ?? [], text: ""), lines: lines))
        }
        for c in p.notes.conversations {
            let lines = c.messages.map(\.text).filter { !$0.isEmpty }.map { (ids: [String](), line: Line($0, &folder)) }
            guard !lines.isEmpty else { continue }
            out.passages.append(Passage(hit: SearchHit(id: "ask:" + c.id, place: .question, noteID: c.id, paragraphID: c.anchor?.paragraphID,
                                                       sentenceIDs: c.anchor?.sentenceIDs ?? [], text: ""), lines: lines))
        }
        guard let doc = p.document else { return out }
        let paper = doc.paper
        func plain(_ s: String) -> String { s.contains("⟦") ? PaperText.plain(s, inlineMath: paper.inlineMath) : s }
        if !paper.authors.isEmpty { out.authors = Line(paper.authors.joined(separator: ", "), &folder) }
        if let id = paper.arxivId { out.number = Line(id, &folder) }
        for paragraph in paper.translatableParagraphs() {
            let done = doc.translation.paragraphs[paragraph.id].flatMap { $0.status == .done ? $0 : nil }
            if paragraph.id == paper.title.id {
                out.translatedTitle = done.map { Line(plain($0.text), &folder) }
                continue
            }
            let lines = (done?.sentences ?? []).map { (ids: $0.src, line: Line(plain($0.ko), &folder)) }
                + paragraph.sentences.map { (ids: [$0.id], line: Line(plain($0.text), &folder)) }
            guard !lines.isEmpty else { continue }
            out.passages.append(Passage(hit: SearchHit(id: paragraph.id, place: .text, paragraphID: paragraph.id, text: ""), lines: lines))
        }
        return out
    }
}
