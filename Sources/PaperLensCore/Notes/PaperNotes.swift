import Foundation

/// The very words that were selected in one paragraph. Reader/marks.js and the PDF view look them up again.
public struct NotePiece: Codable, Hashable, Sendable {
    public enum Side: String, Codable, Sendable { case ko, src }
    public var paragraphID: String
    /// Where they were selected: in the translation or in the original. nil (memos from before 0.0.6) = look in both.
    public var side: Side?
    public var text: String
    /// The words right before them, to tell apart places with the same words.
    public var before: String
    /// Hash of the paragraph's source text: finds the paragraph again when ids shift.
    public var place: String?

    public init(paragraphID: String, side: Side?, text: String, before: String = "", place: String? = nil) {
        self.paragraphID = paragraphID; self.side = side; self.text = text; self.before = before; self.place = place
    }

    /// Where the words are in a text: `[start, end)` of its characters without spaces and hyphens. The same rule as `find` in marks.js.
    public static func find(_ text: String, before: String, in key: [Character]) -> Range<Int>? {
        best(matches(text, in: key), before: Self.key(before), in: key)
    }

    static func matches(_ text: String, in key: [Character]) -> [Range<Int>] {
        let want = Self.key(text)
        guard !want.isEmpty, want.count <= key.count else { return [] }
        return (0...(key.count - want.count)).filter { key[$0] == want[0] && key[$0..<($0 + want.count)].elementsEqual(want) }.map { $0..<($0 + want.count) }
    }

    /// Of several places the one with the most of the same words before it, the first when they are alike.
    static func best(_ places: [Range<Int>], before: [Character], in key: [Character]) -> Range<Int>? {
        var best: Range<Int>?, score = -1
        for place in places {
            var same = 0
            while same < before.count, same < place.lowerBound, key[place.lowerBound - 1 - same] == before[before.count - 1 - same] { same += 1 }
            if same > score { best = place; score = same }
        }
        return best
    }

    /// The pieces a page script reported. The site of a web page can write such a message, too: nothing long gets in.
    public static func list(_ value: Any?) -> [NotePiece] {
        ((value as? [[String: Any]]) ?? []).prefix(40).compactMap { d in
            guard let id = d["paragraphID"] as? String, id.count <= 64, let text = d["text"] as? String else { return nil }
            return NotePiece(paragraphID: id, side: (d["side"] as? String).flatMap(Side.init), text: String(text.prefix(2000)),
                             before: String((d["before"] as? String ?? "").suffix(24)))
        }
    }

    public static func key(_ text: String) -> [Character] { text.filter { !isSkipped($0) }.map { $0 } }

    public static func isSkipped(_ c: Character) -> Bool { c.isWhitespace || "-\u{AD}\u{200B}\u{2010}\u{2011}".contains(c) }
}

/// The sentences a memo or a question is attached to. The source text is stored next to the ids because
/// ids shift when a page is read again (see `PaperNotes.reanchor`).
public struct NoteAnchor: Codable, Hashable, Sendable {
    public var paragraphID: String
    /// Source sentence ids ("p9-s3"). Empty = the whole paragraph.
    public var sentenceIDs: [String]
    /// What the reader selected, as shown on screen.
    public var quote: String
    /// Source text of those sentences.
    public var source: String
    /// True when the text was not found any more after the page changed.
    public var missing: Bool?
    /// The selected words, paragraph by paragraph: only these are coloured.
    public var pieces: [NotePiece]?

    public init(paragraphID: String, sentenceIDs: [String], quote: String, source: String, missing: Bool? = nil, pieces: [NotePiece]? = nil) {
        self.paragraphID = paragraphID; self.sentenceIDs = sentenceIDs
        self.quote = quote; self.source = source; self.missing = missing; self.pieces = pieces
    }

    /// The words to show for it.
    public var words: String { quote.isEmpty ? source : quote }

    /// Builds an anchor from what a view reported; nil when the paragraph does not exist.
    public init?(paper: Paper, paragraphID: String, sentenceIDs: [String], quote: String, pieces: [NotePiece] = []) {
        guard let p = paper.paragraph(id: paragraphID) else { return nil }
        let wanted = Set(sentenceIDs)
        let picked = p.sentences.filter { wanted.contains($0.id) }
        self.init(paragraphID: paragraphID, sentenceIDs: picked.map(\.id),
                  quote: TextNormalizer.collapseWhitespace(quote),
                  source: (picked.isEmpty ? p.sentences : picked).map(\.text).joined(separator: " "))
        let kept = pieces.compactMap { piece -> NotePiece? in
            guard let p = paper.paragraph(id: piece.paragraphID), !NotePiece.key(piece.text).isEmpty else { return nil }
            var piece = piece
            piece.place = Self.place(of: p)
            return piece
        }
        if !kept.isEmpty { self.pieces = kept }
    }

    static func place(of p: Paragraph) -> String { String(Hashing.sha256(PaperNotes.key(p.text)).prefix(16)) }
}

public struct Memo: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var anchor: NoteAnchor?
    public var text: String
    /// Set when the memo is a saved answer: who answered, the question, and the chat message it came from.
    public var agent: String?
    public var question: String?
    public var messageID: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, anchor: NoteAnchor?, text: String, agent: String? = nil,
                question: String? = nil, messageID: String? = nil, createdAt: Date = Date()) {
        self.id = id; self.anchor = anchor; self.text = text; self.agent = agent
        self.question = question; self.messageID = messageID
        self.createdAt = createdAt; self.updatedAt = createdAt
    }
}

public struct ChatMessage: Codable, Hashable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public var id: String
    public var role: Role
    public var text: String
    /// Which agent was asked / answered (`AskAgent.rawValue`).
    public var agent: String
    /// The model that answered and its effort, as shown to the reader ("Opus 5.6", "high"). Not known for older answers.
    public var model: String?
    public var effort: String?
    public var date: Date
    /// Why there is no answer (the message text is then what arrived before it stopped).
    public var error: String?
    /// Places in the paper that were added to this question.
    public var quotes: [NoteAnchor]?

    public init(id: String = UUID().uuidString, role: Role, text: String, agent: String, model: String? = nil, effort: String? = nil,
                date: Date = Date(), error: String? = nil, quotes: [NoteAnchor]? = nil) {
        self.id = id; self.role = role; self.text = text; self.agent = agent; self.model = model; self.effort = effort; self.date = date; self.error = error
        self.quotes = quotes
    }
}

public struct Conversation: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// nil = a question about the whole paper.
    public var anchor: NoteAnchor?
    public var messages: [ChatMessage]
    /// The CLI session that already knows this conversation, and which agent it belongs to.
    public var sessionAgent: String?
    public var sessionID: String?
    public var createdAt: Date

    public init(id: String = UUID().uuidString, anchor: NoteAnchor?, messages: [ChatMessage] = [], createdAt: Date = Date()) {
        self.id = id; self.anchor = anchor; self.messages = messages; self.createdAt = createdAt
    }

    /// The name of a place that was added to a question later. The place the conversation began with goes by the id alone.
    public static func quoteID(_ conversation: String, message: String, _ n: Int) -> String { "\(conversation)/\(message)/\(n)" }

    /// The conversation a place belongs to, and the question it was added to.
    public static func parts(ofQuoteID id: String) -> (conversation: String, message: String?) {
        let parts = id.split(separator: "/").map(String.init)
        return (parts.first ?? id, parts.count > 1 ? parts[1] : nil)
    }

    /// What a kept answer is about: what was added to its question, else what the conversation began with.
    public func anchor(ofAnswer messageID: String) -> NoteAnchor? {
        guard let i = messages.firstIndex(where: { $0.id == messageID }) else { return anchor }
        return messages[..<i].last { $0.role == .user }?.quotes?.first ?? anchor
    }
}

/// Memos, questions and the bookmark of one paper: `notes.json` in the paper's directory.
public struct PaperNotes: Codable, Hashable, Sendable {
    public static let fileName = "notes.json"
    public var version = 1
    public var memos: [Memo] = []
    public var conversations: [Conversation] = []
    public var bookmark: Bookmark?

    public init() {}

    public var isEmpty: Bool { memos.isEmpty && conversations.isEmpty && bookmark == nil }

    public static func load(from directory: URL) -> PaperNotes {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return PaperNotes() }
        if let notes = try? JSONCoding.decoder.decode(PaperNotes.self, from: data) { return notes }
        JSONCoding.setAside(url)
        return PaperNotes()
    }

    public func save(to directory: URL) throws {
        let url = directory.appendingPathComponent(Self.fileName)
        if isEmpty, !FileManager.default.fileExists(atPath: url.path) { return }
        try JSONCoding.encoder.encode(self).write(to: url, options: .atomic)
    }

    // MARK: Anchors

    /// Finds every anchor again by its source text after the paper's paragraphs changed. Returns how many
    /// memos and questions have one that could not be found (it keeps its text and is marked `missing`).
    @discardableResult
    public mutating func reanchor(in paper: Paper) -> Int {
        var lost = 0
        let places = Dictionary(paper.translatableParagraphs().map { (NoteAnchor.place(of: $0), $0.id) }, uniquingKeysWith: { a, _ in a })
        func fix(_ anchor: NoteAnchor) -> NoteAnchor {
            var a = anchor
            if !Self.find(&a, in: paper) { a.missing = true; lost += 1; return a }
            // The pieces go along; one in another paragraph is looked for by that paragraph's text.
            let moved = a.paragraphID
            a.pieces = a.pieces?.compactMap { piece in
                var piece = piece
                if piece.paragraphID == anchor.paragraphID { piece.paragraphID = moved } else {
                    guard let there = places[piece.place ?? ""] else { return nil }
                    piece.paragraphID = there
                }
                return piece
            }
            return a
        }
        for i in memos.indices { if let a = memos[i].anchor { memos[i].anchor = fix(a) } }
        for i in conversations.indices {
            let before = lost
            // However many places of it are gone, it is one question.
            defer { lost = min(lost, before + 1) }
            if let a = conversations[i].anchor { conversations[i].anchor = fix(a) }
            for k in conversations[i].messages.indices { conversations[i].messages[k].quotes = conversations[i].messages[k].quotes?.map(fix) }
        }
        return lost
    }

    /// Puts an anchor on the sentences that have its source text now; false when they are gone.
    static func find(_ a: inout NoteAnchor, in paper: Paper) -> Bool {
        let paragraphs = paper.translatableParagraphs()
        let want = key(a.source)
        // The old place first, so repeated text stays where it was.
        for p in paragraphs.filter({ $0.id == a.paragraphID }) + paragraphs {
            if a.sentenceIDs.isEmpty {
                guard key(p.text) == want else { continue }
                a.paragraphID = p.id; a.missing = nil
                return true
            }
            let n = a.sentenceIDs.count
            guard n <= p.sentences.count else { continue }
            for start in 0...(p.sentences.count - n) {
                let run = p.sentences[start..<(start + n)]
                guard key(run.map(\.text).joined(separator: " ")) == want else { continue }
                a.paragraphID = p.id; a.sentenceIDs = run.map(\.id); a.missing = nil
                return true
            }
        }
        return false
    }

    static func key(_ text: String) -> String {
        TextNormalizer.collapseWhitespace(text.replacingOccurrences(of: "⟦[^⟧]*⟧", with: " ", options: .regularExpression))
    }

    /// Memos in reading order; memos without a place come last, oldest first.
    public func memosInOrder(of paper: Paper?) -> [Memo] {
        let order = Self.order(of: paper)
        return memos.sorted { Self.rank($0.anchor, order, $0.createdAt) < Self.rank($1.anchor, order, $1.createdAt) }
    }

    private static func order(of paper: Paper?) -> [String: Int] {
        var out: [String: Int] = [:]
        for (i, p) in (paper?.translatableParagraphs() ?? []).enumerated() where out[p.id] == nil { out[p.id] = i }
        return out
    }

    private static func rank(_ a: NoteAnchor?, _ order: [String: Int], _ date: Date) -> (Int, Int, Date) {
        guard let a, a.missing != true, let i = order[a.paragraphID] else { return (Int.max, 0, date) }
        let s = a.sentenceIDs.first.flatMap { $0.split(separator: "s").last.flatMap { Int($0) } } ?? 0
        return (i, s, date)
    }

    // MARK: Marks

    /// A highlighted place for the page scripts and the PDF view.
    public struct Mark: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case memo, ask }
        /// Of the memo or the conversation; `Conversation.quoteID` for a place that was added to a later question.
        public var id: String
        public var kind: Kind
        public var paragraphID: String
        public var sentenceIDs: [String]
        /// 0-based positions of those sentences in the paragraph (the web page script counts this way).
        public var indexes: [Int]
        /// The words to colour. Empty = nothing was selected: the whole sentences are meant.
        public var pieces: [NotePiece]

        /// "memo:<id>" / "ask:<id>", as the pages name it.
        public var token: String { kind.rawValue + ":" + id }

        /// Which of the marks at a click opens: memos before questions, and with every further click the next one.
        /// The same as `next` in marks.js.
        public static func next(_ tokens: [String], after open: String?) -> String? {
            let order = tokens.filter { $0.hasPrefix("memo:") } + tokens.filter { $0.hasPrefix("ask:") }
            guard !order.isEmpty else { return nil }
            return order[((open.flatMap(order.firstIndex(of:)) ?? -1) + 1) % order.count]
        }
    }

    public func marks(in paper: Paper) -> [Mark] {
        let paragraphs = Dictionary(paper.translatableParagraphs().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func mark(_ id: String, _ kind: Mark.Kind, _ anchor: NoteAnchor?) -> Mark? {
            guard let a = anchor, a.missing != true, let p = paragraphs[a.paragraphID] else { return nil }
            let wanted = Set(a.sentenceIDs)
            // Older anchors only have the quote; its words are looked for in both languages.
            let pieces = a.pieces ?? (a.quote.isEmpty ? [] : [NotePiece(paragraphID: a.paragraphID, side: nil, text: a.quote)])
            return Mark(id: id, kind: kind, paragraphID: a.paragraphID, sentenceIDs: a.sentenceIDs,
                        indexes: p.sentences.enumerated().filter { wanted.contains($0.element.id) }.map(\.offset), pieces: pieces)
        }
        let asked = conversations.flatMap { c in
            [mark(c.id, .ask, c.anchor)] + c.messages.flatMap { m in
                (m.quotes ?? []).enumerated().map { mark(Conversation.quoteID(c.id, message: m.id, $0.offset), .ask, $0.element) }
            }
        }
        return asked.compactMap { $0 } + memos.compactMap { mark($0.id, .memo, $0.anchor) }
    }

    public static func marksJSON(_ marks: [Mark]) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(marks)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }
}

public enum PaperText {
    /// Stored text for people: math placeholders become readable symbols, formatting placeholders vanish.
    public static func plain(_ text: String, inlineMath: [String: String]) -> String {
        replace(text) { inlineMath[$0].map(LaTeXPlainText.render) ?? "" }
    }

    /// Stored text for an agent: math stays LaTeX.
    public static func latex(_ text: String, inlineMath: [String: String]) -> String {
        replace(text) { inlineMath[$0].map { "$\($0)$" } ?? "" }
    }

    private static func replace(_ text: String, _ value: (String) -> String) -> String {
        var out = "", rest = Substring(text)
        while let open = rest.firstIndex(of: "⟦"), let close = rest[open...].firstIndex(of: "⟧") {
            out += rest[..<open]
            out += value(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
        }
        return TextNormalizer.collapseWhitespace(out + rest)
    }
}
