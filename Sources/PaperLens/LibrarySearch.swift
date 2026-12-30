import SwiftUI
import AppKit
import PaperLensCore

/// The search over the whole library. Kept apart from `AppStore`, so typing redraws the list only.
@MainActor
final class LibrarySearch: ObservableObject {
    enum Scope: Hashable { case content, names }

    @Published var text = "" { didSet { if text != oldValue { fresh = true; run() } } }
    /// What the words are looked for in. Content unless somebody chooses otherwise.
    @Published var scope = Scope.content { didSet { if scope != oldValue { cursor = nil } } }
    /// Both answers, so the tabs can tell where there is something.
    @Published private(set) var content: SearchResults?
    @Published private(set) var names: SearchResults?
    var results: SearchResults? { scope == .content ? content : names }
    /// Set when an answer takes a moment (the first search reads the whole library).
    @Published private(set) var busy = false
    /// Papers whose places are all listed.
    @Published var unfolded: Set<String> = []
    /// The row the arrow keys are on.
    @Published var cursor: String?
    @Published private(set) var focusToken = 0
    var papers: () -> [SearchPaper] = { [] }

    /// The words changed since the last answer: the place in the list starts over with the next one.
    private var fresh = false
    private let index = PaperSearch()
    private var task: Task<Void, Never>?

    func focus() { focusToken += 1 }

    /// Again with the same words: the library or its notes changed.
    func refresh() { if results != nil { run() } }

    private func run() {
        task?.cancel()
        guard let query = SearchQuery(text) else {
            content = nil; names = nil; busy = false; cursor = nil; unfolded = []
            return
        }
        let papers = papers(), index = index
        task = Task { [weak self] in
            let slow = Task { try await Task.sleep(for: .seconds(0.25)); self?.busy = true }
            let found = await index.find(query, in: papers)
            slow.cancel()
            guard !Task.isCancelled, let self else { return }
            self.busy = false
            (self.content, self.names) = found
            if self.fresh { self.fresh = false; self.cursor = nil; self.unfolded = [] }
        }
    }

    // MARK: Rows

    enum Row: Identifiable {
        case paper(SearchMatch)
        case hit(SearchMatch, SearchHit)

        var id: String {
            switch self {
            case .paper(let m): return m.id
            case .hit(let m, let h): return m.id + " " + h.id
            }
        }
    }

    /// Papers, each followed by the first place it says so, or by all of them when unfolded.
    var rows: [Row] {
        (results?.papers ?? []).flatMap { m in
            [.paper(m)] + (unfolded.contains(m.id) ? m.hits : Array(m.hits.prefix(1))).map { .hit(m, $0) }
        }
    }

    func move(_ step: Int) {
        let ids = rows.map(\.id)
        guard !ids.isEmpty else { return }
        guard let at = cursor.flatMap(ids.firstIndex(of:)) else { cursor = step > 0 ? ids.first : ids.last; return }
        cursor = ids[min(ids.count - 1, max(0, at + step))]
    }
}

extension AppStore {
    func openSearch() {
        figures.close()
        showSettings = false
        sidebarVisible = true
        search.focus()
    }

    func searchPapers() -> [SearchPaper] {
        // In the order of the sidebar.
        let order = folders.items.flatMap { item -> [String] in
            switch item {
            case .paper(let id): return [id]
            case .folder(let f): return f.papers
            }
        }
        return order.compactMap { id in
            entry(id).map { SearchPaper(id: id, title: $0.title, folder: folders.folder(containing: id)?.name, document: document(for: id), notes: notes(for: id)) }
        }
    }

    /// Opens a found paper: at the given place, else at the first one when it was found by what it says.
    func open(_ match: SearchMatch, at hit: SearchHit? = nil) {
        guard entry(match.id) != nil else { return }
        if selectedID != match.id { selectedID = match.id }
        guard let hit = hit ?? match.hits.first else { return }
        let anchor = hit.paragraphID.map { NoteAnchor(paragraphID: $0, sentenceIDs: hit.sentenceIDs, quote: "", source: "") }
        switch hit.place {
        case .text: jump(to: anchor)
        case .memo:
            guard let memo = notes(for: match.id).memos.first(where: { $0.id == hit.noteID }) else { return }
            panel.tab = .memo
            panelVisible = true
            openMemo(memo)
        case .question:
            if let id = hit.noteID { showConversation(id) }
            jump(to: anchor)
        }
    }

    func openRow(_ id: String?) {
        switch search.rows.first(where: { id == nil || $0.id == id }) {
        case .paper(let m): open(m)
        case .hit(let m, let h): open(m, at: h)
        case nil: break
        }
    }
}

// MARK: - Views

struct SearchField: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var search: LibrarySearch
    @State private var focused = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let engaged = focused || !search.text.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Group {
                    if search.busy { ProgressView().controlSize(.mini) } else { Image(systemName: "magnifyingglass").font(.system(size: 12.5)) }
                }
                .foregroundStyle(PL.subtle)
                .frame(width: 15)
                LiveField(text: $search.text, prompt: search.scope == .content ? L("Search the text") : L("Search titles and authors"), focusToken: search.focusToken,
                          onFocus: { focused = $0 }, onKey: key)
                    .frame(height: 18)
                if !search.text.isEmpty {
                    Button { search.text = ""; search.focus() } label: { Label(L("Clear"), systemImage: "xmark") }
                        .buttonStyle(IconStyle(size: 22))
                        .help(L("Clear (esc)"))
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 5)
            .frame(height: 34)
            .card(radius: 10)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PL.accent.opacity(focused ? 0.7 : 0), lineWidth: 1.5))
            .onTapGesture { search.focus() }
            .help(L("Find in all papers (⇧⌘F)"))
            if engaged {
                PillTabs(items: [.init(value: LibrarySearch.Scope.content, title: title(L("Text"), search.content)),
                                 .init(value: .names, title: title(L("Titles"), search.names))],
                         selection: search.scope, raised: true) { search.scope = $0 }
                    .transition(.opacity)
            }
        }
        .animation(still ? nil : .easeOut(duration: 0.16), value: engaged)
        // The next search starts with content again.
        .onChange(of: engaged) { if !engaged { search.scope = .content } }
    }

    private func title(_ name: String, _ results: SearchResults?) -> String { results.map { "\(name) \($0.papers.count)" } ?? name }

    private func key(_ key: LiveField.Key) {
        switch key {
        case .down: search.move(1)
        case .up: search.move(-1)
        case .enter: store.openRow(search.cursor)
        case .escape: if search.text.isEmpty { NSApp.keyWindow?.makeFirstResponder(nil) } else { search.text = "" }
        }
    }
}

/// A text field that tells what it holds on every key, a Hangul syllable still being put together included.
/// SwiftUI's own field keeps such a syllable to itself until it is finished.
struct LiveField: NSViewRepresentable {
    enum Key { case up, down, enter, escape }

    @Binding var text: String
    let prompt: String
    let focusToken: Int
    let onFocus: (Bool) -> Void
    let onKey: (Key) -> Void

    final class Field: NSTextField {
        var onFocus: (Bool) -> Void = { _ in }
        var onEdit: () -> Void = {}
        private var asked = false
        private var edits: NSObjectProtocol?

        /// Only for somebody: a new window would give the keyboard to the first field it finds.
        override var acceptsFirstResponder: Bool {
            guard super.acceptsFirstResponder else { return false }
            return asked || [.leftMouseDown, .keyDown].contains(NSApp.currentEvent?.type)
        }

        func takeFocus() {
            // Already being typed in: `selectText` would end the editing and begin it anew without telling.
            if let editor = currentEditor() { editor.selectAll(nil); return }
            asked = true
            window?.makeFirstResponder(self)
            asked = false
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            stopListening()
            // The field hears of a syllable only when it is finished; the editor's storage changes with every key.
            if let storage = (currentEditor() as? NSTextView)?.textStorage {
                edits = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self] _ in
                    DispatchQueue.main.async { self?.onEdit() }
                }
            }
            DispatchQueue.main.async { [weak self] in self?.onFocus(true) }
            return true
        }

        /// AppKit also says this while the keyboard stays, as when the prompt of an empty field changes.
        override func textDidEndEditing(_ notification: Notification) {
            super.textDidEndEditing(notification)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentEditor() == nil else { return }
                self.stopListening()
                self.onFocus(false)
            }
        }

        private func stopListening() {
            if let edits { NotificationCenter.default.removeObserver(edits) }
            edits = nil
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LiveField
        var focusToken: Int
        /// What field and binding last agreed on. Only a newer binding is written into the field: a key pressed
        /// since then is still on its way here and must not be undone.
        var agreed = ""
        init(_ parent: LiveField) { self.parent = parent; focusToken = parent.focusToken }

        /// The editor's own text: asking the field would finish the syllable.
        func edited(_ field: NSTextField?) {
            guard let now = field?.currentEditor()?.string, now != agreed else { return }
            agreed = now
            parent.text = now
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): parent.onKey(.down)
            case #selector(NSResponder.moveUp(_:)): parent.onKey(.up)
            case #selector(NSResponder.insertNewline(_:)): parent.onKey(.enter)
            case #selector(NSResponder.cancelOperation(_:)): parent.onKey(.escape)
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.font = .systemFont(ofSize: 13)
        field.textColor = PL.textNS
        field.delegate = context.coordinator
        field.onEdit = { [weak field, weak c = context.coordinator] in c?.edited(field) }
        field.setAccessibilityLabel(L("Search papers"))
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        let c = context.coordinator
        c.parent = self
        field.onFocus = onFocus
        if field.placeholderAttributedString?.string != prompt {
            field.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [.foregroundColor: PL.subtleNS, .font: NSFont.systemFont(ofSize: 13)])
        }
        if text != c.agreed { c.agreed = text; field.stringValue = text }
        if c.focusToken != focusToken {
            c.focusToken = focusToken
            DispatchQueue.main.async { field.takeFocus() }
        }
    }
}

struct SearchList: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var search: LibrarySearch

    var body: some View {
        if let results = search.results {
            let rows = search.rows
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            view(row, results).id(row.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                }
                .scrollIndicators(.automatic)
                .onChange(of: search.cursor) { if let id = search.cursor { scroller.scrollTo(id) } }
            }
            .overlay(alignment: .top) {
                if rows.isEmpty {
                    Text(search.scope == .content ? L("No paper has\nthese words.") : L("No title or author\nhas these words."))
                        .font(.system(size: 12.5)).lineSpacing(3)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(PL.muted)
                        .padding(.top, 48)
                }
            }
        }
    }

    @ViewBuilder private func view(_ row: LibrarySearch.Row, _ results: SearchResults) -> some View {
        switch row {
        case .paper(let m):
            FoundPaper(match: m, results: results, selected: store.selectedID == m.id, onCursor: search.cursor == m.id, unfolded: search.unfolded.contains(m.id)) {
                if search.unfolded.remove(m.id) == nil { search.unfolded.insert(m.id) }
            }
        case .hit(let m, let h):
            FoundPlace(match: m, hit: h, results: results, onCursor: search.cursor == row.id)
        }
    }
}

private struct FoundPaper: View {
    @EnvironmentObject var store: AppStore
    let match: SearchMatch
    let results: SearchResults
    let selected: Bool
    let onCursor: Bool
    let unfolded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(marked(results.parts(match.title)))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? PL.text : PL.text2)
                .lineLimit(2).lineSpacing(1.5)
            if let reason = match.reason {
                Text(marked(results.parts(reason, lead: 14))).font(.system(size: 11.5)).foregroundStyle(PL.muted).lineLimit(2)
            }
            HStack(spacing: 6) {
                if let folder = match.folder {
                    HStack(spacing: 4) {
                        Image(systemName: "folder").font(.system(size: 10))
                        Text(folder).lineLimit(1).truncationMode(.tail)
                    }
                }
                if match.hits.count > 1 {
                    Button(action: toggle) {
                        HStack(spacing: 3) {
                            Text(places)
                            Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(unfolded ? 90 : 0))
                        }
                        .foregroundStyle(PL.accent)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(1)
                    .help(unfolded ? L("Hide places") : L("Show all places"))
                }
            }
            .font(.system(size: 11.5)).monospacedDigit()
            .foregroundStyle(PL.subtle)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 12).padding(.trailing, 10)
        .padding(.top, 8).padding(.bottom, match.hits.isEmpty ? 8 : 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(FoundRow(selected: selected, onCursor: onCursor) { store.open(match) })
        .help(match.title)
    }

    private var places: String {
        func count(_ place: SearchHit.Place) -> Int { match.hits.filter { $0.place == place }.count }
        let memos = count(.memo), questions = count(.question), text = count(.text)
        return [memos > 0 ? L("\(memos) in notes") : nil, questions > 0 ? L("\(questions) in questions") : nil, text > 0 ? L("\(text) in the text") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct FoundPlace: View {
    @EnvironmentObject var store: AppStore
    let match: SearchMatch
    let hit: SearchHit
    let results: SearchResults
    let onCursor: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if hit.place != .text {
                Label(hit.place == .memo ? L("Note") : L("Question"), systemImage: hit.place == .memo ? "note.text" : "bubble.left")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PL.subtle)
            }
            Text(marked(results.parts(hit.text.split(whereSeparator: \.isWhitespace).joined(separator: " "), lead: 18)))
                .font(.system(size: 12)).foregroundStyle(PL.muted)
                .lineLimit(3).lineSpacing(2)
        }
        .padding(.leading, 12).padding(.trailing, 10)
        .padding(.top, 4).padding(.bottom, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(FoundRow(selected: false, onCursor: onCursor) { store.open(match, at: hit) })
    }
}

/// The ground of a row: a white card for the open paper, light under the pointer, outlined under the arrow keys.
private struct FoundRow: ViewModifier {
    let selected: Bool
    let onCursor: Bool
    let open: () -> Void
    @State private var over = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        content
            .background {
                if selected { shape.fill(PL.card).shadow(color: .black.opacity(0.1), radius: 1, y: 1).overlay(shape.strokeBorder(PL.line)) }
                else { shape.fill(over || onCursor ? PL.hover : .clear) }
            }
            .overlay(shape.strokeBorder(PL.accent.opacity(onCursor ? 0.55 : 0), lineWidth: 1.5))
            .padding(.bottom, 2)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .onHover { over = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, open)
    }
}

private func marked(_ parts: [SearchPart]) -> AttributedString {
    var out = AttributedString()
    for p in parts {
        var s = AttributedString(p.text)
        if p.marked { s.backgroundColor = PL.found; s.foregroundColor = PL.text }
        out += s
    }
    return out
}
