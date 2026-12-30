import SwiftUI
import UniformTypeIdentifiers
import PaperLensCore

struct LibrarySidebar: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var search: LibrarySearch

    var body: some View {
        // The results take the place of the list, which stays as it was underneath.
        let searching = search.results != nil
        VStack(spacing: 0) {
            SearchField(search: search)
                .padding(.horizontal, 12)
                .padding(.top, 2)
            SidebarOutline()
                .opacity(searching ? 0 : 1)
                .allowsHitTesting(!searching)
                .accessibilityHidden(searching)
                .overlay { if searching { SearchList(search: search) } }
                .overlay {
                    if store.library.isEmpty {
                        Text(L("No papers yet.\nUse the button below\nor drop files here."))
                            .font(.system(size: 12.5)).lineSpacing(3)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(PL.muted)
                    }
                }
                // Rows fade out under the field and the buttons instead of being cut.
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 6)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
                    }
                }
            HStack(spacing: 8) {
                Button { store.showAddSheet = true } label: {
                    Label(L("Add paper"), systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(GlossyStyle())
                .help(L("Add paper (⌘N)"))
                Button { store.newFolder() } label: { Label(L("New Folder"), systemImage: "folder.badge.plus") }
                    .buttonStyle(IconStyle(size: 34, on: true))
                    .help(L("New Folder"))
            }
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
        .onChange(of: store.library.map(\.id)) { search.refresh() }
        .onChange(of: store.folders) { search.refresh() }
        .onChange(of: store.notesRevision) { search.refresh() }
    }
}

struct LibraryRow: View {
    let entry: LibraryEntry
    let active: Bool
    var selected = false
    var notes: NoteCount? = nil
    /// Takes the place of the progress ("차례 기다리는 중", "멈춤 30/300").
    var note: String? = nil
    var bookmark: Bookmark? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? PL.text : PL.text2)
                .lineLimit(2)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 0) {
                // A long section name gives way to the numbers after it.
                Text(status).truncationMode(.tail)
                if !counts.isEmpty { Text(counts).layoutPriority(1) }
            }
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(statusColor)
            .lineLimit(1)
            if active, entry.total > 0 {
                Bar(value: Double(entry.done) / Double(entry.total), color: entry.failed > 0 ? PL.warn : PL.accent)
                    .padding(.top, 5)
            } else if let bookmark {
                Bar(value: Double(bookmark.percent) / 100, color: PL.read, height: 3, label: L("Read so far"))
                    .padding(.top, 5)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(entry.title)
    }

    /// "번역 완료" makes room for how far the paper was read; anything else about the translation stays.
    private var status: String {
        if let bookmark, note == nil, !active, entry.status == .ready, entry.total > 0, entry.failed == 0, entry.done >= entry.total {
            return ["\(bookmark.percent)%", bookmark.section].compactMap { $0 }.joined(separator: " · ")
        }
        return note ?? entry.progressText
    }

    private var counts: String {
        let memos = notes?.memos ?? 0, questions = notes?.questions ?? 0
        return (memos > 0 ? " · " + L("\(memos, "note")") : "") + (questions > 0 ? " · " + L("\(questions, "question")") : "")
    }

    private var statusColor: Color {
        switch entry.status {
        case .failed: return PL.bad
        case .translating, .importing: return PL.accent
        case .ready: return entry.failed > 0 || note != nil ? PL.warn : PL.subtle
        }
    }
}

struct FolderRow: View {
    let name: String
    let count: Int
    let open: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(PL.subtle)
                .rotationEffect(.degrees(open ? 90 : 0))
                .animation(.easeOut(duration: 0.18), value: open)
                .frame(width: 12)
            Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(PL.muted)
            Text(name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(PL.text2).lineLimit(1)
            Spacer(minLength: 4)
            Text("\(count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(PL.subtle)
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .frame(height: 30)
        .contentShape(Rectangle())
    }
}
