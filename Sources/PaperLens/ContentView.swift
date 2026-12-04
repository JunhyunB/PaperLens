import SwiftUI
import UniformTypeIdentifiers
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
        .overlay(alignment: .topTrailing) { if store.findVisible { FindBar() } }
        .sheet(isPresented: $store.showAddSheet) { AddPaperSheet() }
        .background { Color.clear.sheet(isPresented: $store.showSetup) { SetupView().environmentObject(store) } }
        .navigationTitle(store.selectedEntry?.title ?? "PaperLens")
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {
            Picker("보기", selection: Binding(get: { store.readerMode }, set: { store.setMode($0) })) {
                Text("번역").tag(ReaderMode.translation)
                Text("대조").tag(ReaderMode.compare)
                if store.selectedIsWeb { Text("원문").tag(ReaderMode.original) }
                if store.selectedHasLayout { Text("PDF 대조").tag(ReaderMode.layoutPDF) }
            }
            .pickerStyle(.segmented)
            .frame(width: store.selectedHasLayout || store.selectedIsWeb ? 220 : 140)
            .disabled(store.selectedID == nil)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            EngineMenu()
            if let message = store.statusMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 360, alignment: .trailing)
            }
            if store.selectedID.map({ store.renderingIDs.contains($0) }) == true {
                ProgressView().controlSize(.small).help("번역 PDF 생성 중")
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
        } else if let id = store.selectedID, store.isWeb(id) {
            if let index = store.webIndex(for: id), let url = URL(string: index.url) {
                WebPaperView(entryID: id, url: url, index: index)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(store.selectedEntry?.progressText ?? "").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if store.readerMode == .layoutPDF, let id = store.selectedID, let original = store.selectedPDFURL,
                  let translated = store.translatedPDFURL(for: id) {
            LayoutPDFView(originalURL: original, translatedURL: translated, index: store.layoutIndexes[id] ?? store.layoutIndex(for: id),
                          reloadToken: store.layoutReloadToken)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            Text("arXiv 링크나 id, PDF 파일, 웹 페이지 링크를 넣으면 번역본을 만들어 읽을 수 있습니다")
                .font(.title3)
            Text("arXiv 논문은 구조를 읽어 번역 뷰로, PDF는 원본 모양 그대로의 번역 PDF로, 웹 페이지는 원래 화면 그대로 글자만 번역합니다")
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
            TextField("arXiv 링크·id (예: 2404.16130), 웹 페이지 링크, PDF 링크나 파일 경로", text: $input)
                .textFieldStyle(.roundedBorder)
                .frame(width: 460)
                .onSubmit(submit)
            Text("arXiv는 HTML에서 구조를 읽어 오고, 그 밖의 웹 링크는 원래 페이지 위에서 글자만 번역합니다. 가져오기가 끝나면 번역이 자동으로 시작됩니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Divider()
            Toggle("PDF 파일은 레이아웃 유지 모드 (원본 모양 그대로 번역 PDF를 만들고 문장을 서로 연결)", isOn: $store.settings.pdfLayoutMode)
                .font(.callout)
            HStack {
                Button("PDF 파일 선택...") { choosePDF() }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("추가") { submit() }.keyboardShortcut(.defaultAction)
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            if let clip = NSPasteboard.general.string(forType: .string), input.isEmpty,
               ArxivID(parsing: clip) != nil || clip.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("http") {
                input = clip.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func submit() {
        let text = input
        dismiss()
        store.addPaper(text)
    }

    private func choosePDF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        dismiss()
        for url in urls { store.addPDF(url) }
    }
}


/// Quick engine/model switch. Changes are saved at once and used from the next translation batch on.
struct EngineMenu: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Menu {
            Picker("엔진", selection: $store.settings.providerID) {
                Text("Claude CLI").tag("claude-cli")
                Text("Codex CLI").tag("codex-cli")
            }
            if store.settings.providerID == "codex-cli" {
                let models = (store.codexCatalog?.models ?? []).filter { $0.group == "codex" }
                Picker("모델", selection: $store.settings.codexModel) {
                    Text("CLI 기본값" + (store.codexCatalog?.defaultModel.map { " (\($0))" } ?? "")).tag("")
                    ForEach(models) { Text($0.id).tag($0.id) }
                    if !store.settings.codexModel.isEmpty, !models.contains(where: { $0.id == store.settings.codexModel }) {
                        Text(store.settings.codexModel).tag(store.settings.codexModel)
                    }
                }
                let efforts = models.first(where: { $0.id == store.settings.codexModel })?.efforts ?? ["low", "medium", "high", "xhigh"]
                Picker("Reasoning", selection: $store.settings.codexEffort) {
                    Text("CLI 기본값").tag("")
                    ForEach(efforts, id: \.self) { Text($0).tag($0) }
                }
            } else {
                let models = store.claudeModels
                Picker("모델", selection: $store.settings.claudeModel) {
                    ForEach(models) { Text($0.id).tag($0.id) }
                    if !models.contains(where: { $0.id == store.settings.claudeModel }) {
                        Text(store.settings.claudeModel.isEmpty ? "(기본)" : store.settings.claudeModel).tag(store.settings.claudeModel)
                    }
                }
            }
            Divider()
            Button("현재 설정으로 다시 번역...") { store.retranslateSelected() }
                .disabled(store.selectedID == nil || store.isTranslatingSelected)
            SettingsLink { Text("설정...") }
        } label: {
            Label(store.engineLabel, systemImage: "cpu")
        }
        .help("번역 엔진과 모델. 바꾸면 바로 저장되고 다음 배치부터 적용됩니다.")
    }
}
