import Foundation

/// "여기까지 읽음": how far a paper was read. One per paper, kept in `notes.json`.
public struct Bookmark: Codable, Hashable, Sendable {
    /// The last paragraph that was read; the line lies under it.
    public var anchor: NoteAnchor
    public var date: Date
    /// How much of the text lies before the line (0-100), and the section it is in. Stored, so that the
    /// list can show them without opening the paper.
    public var percent: Int
    public var section: String?

    /// `heading` = the heading above that place when the view knows it ("" = none among the paragraphs, then
    /// `words` may have its text); otherwise the order tells.
    public init?(_ document: PaperDocument, order: ReadingOrder, paragraphID: String, heading: String? = nil, words: String = "", date: Date = Date()) {
        guard let anchor = NoteAnchor(paper: document.paper, paragraphID: paragraphID, sentenceIDs: [], quote: ""),
              let percent = order.percent(through: paragraphID) else { return nil }
        self.anchor = anchor; self.date = date; self.percent = percent
        let id = heading ?? order.heading(of: paragraphID)
        section = id.flatMap { order.name(of: $0, in: document) } ?? (words.isEmpty ? nil : words)
    }

    /// "today 14:05", "yesterday 23:10", "Dec 3 21:40", "Dec 3, 2025".
    public func when(now: Date = Date(), calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let time = String(format: "%d:%02d", c.hour ?? 0, c.minute ?? 0)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return L("today \(time)") }
        if days == 1 { return L("yesterday \(time)") }
        var day = Date.FormatStyle(locale: UILanguage.current.locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
        let thisYear = c.year == calendar.component(.year, from: now)
        if !thisYear { day = day.year() }
        return date.formatted(day) + (thisYear ? " \(time)" : "")
    }
}

/// The paragraphs of a paper in the order they are read, and which of them are headings. Web pages and
/// layout PDFs keep their headings among the paragraphs, so their own files have to tell.
public struct ReadingOrder: Sendable {
    public var paragraphs: [Paragraph]
    public var headings: Set<String>
    private var numbers: [String: String] = [:]
    private var place: [String: Int] = [:]
    /// Length of the text before the end of each paragraph.
    private var length: [Int] = []

    public init(paper: Paper, web: WebPageIndex? = nil, layout: LayoutModel? = nil) {
        // Text that a page keeps folded away is not part of what is read from top to bottom.
        let folded = Set((web?.units ?? []).filter { $0.hidden == true }.map(\.id))
        paragraphs = paper.translatableParagraphs().filter { !folded.contains($0.id) }
        headings = []
        if let web {
            let tops = web.units.filter { $0.tag == "H1" }
            for u in web.units where u.tag.count == 2 && u.tag.hasPrefix("H") && (u.tag != "H1" || tops.count > 1) { headings.insert(u.id) }
        } else if let layout {
            let roles = Dictionary(layout.blocks.map { ($0.id, $0.role) }, uniquingKeysWith: { a, _ in a })
            for u in layout.units where u.paragraphID != paper.title.id && u.blockIDs.first.flatMap({ roles[$0] }) == .heading { headings.insert(u.paragraphID) }
        } else {
            for s in paper.sections {
                guard let h = s.heading else { continue }
                headings.insert(h.id)
                numbers[h.id] = s.number
            }
        }
        var sum = 0
        for (i, p) in paragraphs.enumerated() {
            sum += max(1, PaperText.plain(p.text, inlineMath: [:]).count)
            length.append(sum)
            if place[p.id] == nil { place[p.id] = i }
        }
    }

    /// 100 only at the very end.
    public func percent(through id: String) -> Int? {
        guard let i = place[id], let all = length.last else { return nil }
        if i == paragraphs.count - 1 { return 100 }
        return min(99, max(1, Int((100 * Double(length[i]) / Double(all)).rounded())))
    }

    /// The paragraph that ends nearest to that share of the text.
    func paragraph(at percent: Int) -> Paragraph? {
        guard let all = length.last else { return nil }
        let want = Double(all) * Double(percent) / 100
        return length.indices.min { abs(Double(length[$0]) - want) < abs(Double(length[$1]) - want) }.map { paragraphs[$0] }
    }

    public func heading(of id: String) -> String? {
        guard let i = place[id] else { return nil }
        return paragraphs[...i].last { headings.contains($0.id) }?.id
    }

    /// A heading for people: with its number, in translation when there is one.
    func name(of id: String, in document: PaperDocument) -> String? {
        guard let p = document.paper.paragraph(id: id) else { return nil }
        let t = document.translation.paragraphs[id]
        let text = t?.status == .done ? (t?.sentences).map(document.joined) ?? p.text : p.text
        let plain = PaperText.plain(text, inlineMath: document.paper.inlineMath)
        let name = [numbers[id], plain.isEmpty ? nil : plain].compactMap { $0 }.joined(separator: " ")
        return name.isEmpty ? nil : String(name.prefix(200))
    }
}

extension PaperNotes {
    /// Finds the bookmark again after the paper changed. When its paragraph is gone, the line goes to the
    /// place with as much text before it.
    public mutating func reanchorBookmark(in document: PaperDocument, order: ReadingOrder) {
        guard let old = bookmark else { return }
        var a = old.anchor
        if !Self.find(&a, in: document.paper) || order.percent(through: a.paragraphID) == nil {
            guard let p = order.paragraph(at: old.percent) else { return }
            a.paragraphID = p.id
        }
        bookmark = Bookmark(document, order: order, paragraphID: a.paragraphID, date: old.date) ?? old
    }
}
