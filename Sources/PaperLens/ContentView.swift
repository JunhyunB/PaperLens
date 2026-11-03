import SwiftUI
import PaperLensCore

struct ContentView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        NavigationSplitView {
            LibrarySidebar()
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 400)
        } detail: {
            DetailView()
        }
        .toolbar { toolbarContent }
        .sheet(isPresented: $store.showAddSheet) { AddPaperSheet() }
        .navigationTitle(store.selectedEntry?.title ?? "PaperLens")
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {
            Picker("보기", selection: Binding(get: { store.readerMode }, set: { store.setMode($0) })) {
                Text("번역").tag(ReaderMode.translation)
                Text("대조").tag(ReaderMode.compare)
            }
            .pickerStyle(.segmented)
            .frame(width: 140)
            .disabled(store.selectedID == nil)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if let message = store.statusMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 360, alignment: .trailing)
            }
            if store.isTranslatingSelected {
                ProgressView().controlSize(.small)
                Button { store.cancelSelected() } label: { Label("번역 취소", systemImage: "stop.circle") }
            } else if let entry = store.selectedEntry, entry.done < entry.total || entry.total == 0 {
                Button { store.translateSelected() } label: { Label("번역", systemImage: "play.circle") }
                    .help("번역 시작 또는 재개 (⇧⌘T)")
            }
            Button { store.pdfPanelVisible.toggle() } label: {
                Label("PDF", systemImage: store.pdfPanelVisible ? "doc.richtext.fill" : "doc.richtext")
            }
            .disabled(store.selectedPDFURL == nil)
            .help("원본 PDF 패널 (⇧⌘P)")
            Button { store.exportSelected() } label: { Label("Vault", systemImage: "square.and.arrow.up") }
                .disabled(store.selectedID == nil)
                .help("Obsidian vault로 내보내기 (⇧⌘E)")
            Button { store.showAddSheet = true } label: { Label("추가", systemImage: "plus") }
                .help("논문 추가 (⌘N)")
        }
    }
}

struct DetailView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        if store.selectedID == nil {
            EmptyStateView()
        } else {
            HSplitView {
                ReaderView(controller: store.reader)
                    .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                if store.pdfPanelVisible, let url = store.selectedPDFURL {
                    PDFPanel(url: url, jump: store.pdfJump)
                        .frame(minWidth: 340, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

struct EmptyStateView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "text.book.closed")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
            Text("arXiv 링크나 id를 넣으면 번역본을 만들어 읽을 수 있습니다")
                .font(.title3)
            Text("번역문을 읽다가 문장에 마우스를 올리면 원문 문장이 함께 표시됩니다")
                .foregroundStyle(.secondary)
            Button("논문 추가...") { store.showAddSheet = true }
                .keyboardShortcut(.defaultAction)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

struct AddPaperSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("논문 추가").font(.headline)
            TextField("arXiv 링크 또는 id (예: 2404.16130, https://arxiv.org/abs/...)", text: $input)
                .textFieldStyle(.roundedBorder)
                .frame(width: 460)
                .onSubmit(submit)
            Text("arXiv HTML에서 구조를 읽어 오고, 가져오기가 끝나면 번역이 자동으로 시작됩니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("추가") { submit() }.keyboardShortcut(.defaultAction)
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            if let clip = NSPasteboard.general.string(forType: .string), ArxivID(parsing: clip) != nil, input.isEmpty {
                input = clip.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func submit() {
        let text = input
        dismiss()
        store.addPaper(text)
    }
}
