import SwiftUI
import UniformTypeIdentifiers
import PaperLensCore

struct ContentView: View {
    @EnvironmentObject var store: AppStore

    @AppStorage("paperlens.sidebarWidth", store: AppSettings.defaults) private var sidebarWidth = 272.0
    @AppStorage("paperlens.panelWidth", store: AppSettings.defaults) private var panelWidth = 368.0
    /// Set only when opening the panel folded the sidebar, so closing the panel brings it back.
    @State private var sidebarFoldedByPanel = false
    @State private var tabWidth: CGFloat = 200
    @State private var fullScreen = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { g in
            let width = g.size.width
            let side = store.sidebarVisible, panel = store.panelVisible
            let left = side ? CGFloat(sidebarWidth) : PL.gap
            let right = panel ? CGFloat(panelWidth) : PL.gap
            // With the sidebar folded the tab stands right of the window buttons and the sidebar button.
            let lights: CGFloat = fullScreen ? 0 : 78
            let tabLeft = side ? left : lights + 92
            let sheet = SheetShape(left: left, tabLeft: tabLeft, tabWidth: tabWidth, right: right)
            let sheetWidth = max(80, width - left - right)

            ZStack(alignment: .topLeading) {
                PL.chrome
                WindowDragArea().frame(height: PL.barHeight)

                sheet.fill(PL.sheet).shadow(color: .black.opacity(0.05), radius: 5, y: 2).allowsHitTesting(false)

                LibrarySidebar(search: store.search)
                    .frame(width: sidebarWidth, height: max(0, g.size.height - PL.barHeight))
                    .offset(x: side ? 0 : -sidebarWidth, y: PL.barHeight)
                    .opacity(side ? 1 : 0)
                    .allowsHitTesting(side)
                    .accessibilityHidden(!side)

                DetailView()
                    .overlay(alignment: .top) { if store.selectedIsWeb { Rectangle().fill(PL.rim).frame(height: 1) } }
                    .overlay(alignment: .topTrailing) { if store.findVisible { FindBar() } }
                    .frame(width: sheetWidth, height: max(0, g.size.height - PL.barHeight - PL.gap))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: side ? 0 : PL.sheetRadius, bottomLeadingRadius: PL.sheetRadius,
                                                      bottomTrailingRadius: PL.sheetRadius, topTrailingRadius: PL.sheetRadius))
                    .offset(x: left, y: PL.barHeight)

                sheet.stroke(PL.rim, lineWidth: 1).allowsHitTesting(false)

                if panel {
                    NotesPanel(panel: store.panel)
                        .frame(width: panelWidth, height: max(0, g.size.height - PL.barHeight))
                        .offset(x: width - panelWidth, y: PL.barHeight)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                if side {
                    ColumnHandle(width: $sidebarWidth, range: 220...400, edge: .trailing)
                        .frame(height: max(0, g.size.height - PL.barHeight))
                        .offset(x: sidebarWidth - 10, y: PL.barHeight)
                }
                if panel {
                    ColumnHandle(width: $panelWidth, range: 290...540, edge: .leading)
                        .frame(height: max(0, g.size.height - PL.barHeight))
                        .offset(x: width - panelWidth, y: PL.barHeight)
                }

                SidebarButton()
                    .offset(x: side ? sidebarWidth - 46 : lights + 14, y: (PL.barHeight - 32) / 2)

                HStack(spacing: 0) {
                    TabStrip()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabWidth = $0 }
                    StatusStrip(accounts: store.accounts, showsTitle: !side)
                        .padding(.leading, 40 + 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ActionStrip(showsAdd: !side)
                }
                .padding(.leading, tabLeft)
                .padding(.trailing, 14)
                .frame(width: width, height: PL.barHeight)

                FigureOverlay(viewer: store.figures, fullScreen: fullScreen)
            }
            .animation(still ? nil : PL.fold, value: side)
            .animation(still ? nil : PL.fold, value: panel)
            .onChange(of: panel) { makeRoom(width) }
            .onChange(of: store.readerMode) { makeRoom(width) }
        }
        .ignoresSafeArea()
        .frame(minWidth: 940, minHeight: 560)
        .background(WindowSetup(fullScreen: $fullScreen))
        .sheet(isPresented: $store.showAddSheet) { AddPaperSheet() }
        .background { Color.clear.sheet(isPresented: $store.showSetup) { SetupView().environmentObject(store) } }
        .background { Color.clear.sheet(isPresented: $store.showAccounts) { AccountsSheet().environmentObject(store) } }
        .navigationTitle(store.selectedEntry?.title ?? "PaperLens")
    }

    /// The panel next to a document (or next to two) needs the room the sidebar takes on a narrow window.
    private func makeRoom(_ width: CGFloat) {
        let sideBySide = store.readerMode == .compare || store.readerMode == .layoutPDF
        if store.panelVisible, store.sidebarVisible, width - sidebarWidth - panelWidth < (sideBySide ? 860 : 560) {
            sidebarFoldedByPanel = true
            store.sidebarVisible = false
        } else if !store.panelVisible, sidebarFoldedByPanel {
            sidebarFoldedByPanel = false
            store.sidebarVisible = true
        }
    }
}

// MARK: - Top bar

struct SidebarButton: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Button { store.sidebarVisible.toggle() } label: { Label("목록", systemImage: "sidebar.left") }
            .buttonStyle(IconStyle())
            .help(store.sidebarVisible ? "목록 접기 (⌃⌘S)" : "목록 펼치기 (⌃⌘S)")
    }
}

/// What stands in the tab: the ways to read the selected paper.
struct TabStrip: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Group {
            if store.selectedID == nil {
                Text("PaperLens").font(.system(size: 13, weight: .semibold)).foregroundStyle(PL.text).padding(.horizontal, 12)
            } else {
                PillTabs(items: modes, selection: store.readerMode) { store.setMode($0) }
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, 9)
        .frame(height: PL.barHeight)
    }

    private var modes: [PillTabs<ReaderMode>.Item] {
        var out: [PillTabs<ReaderMode>.Item] = [.init(value: .translation, title: "번역"), .init(value: .compare, title: "대조")]
        if store.selectedIsWeb { out.append(.init(value: .original, title: "원문")) }
        if store.selectedHasLayout { out.append(.init(value: .layoutPDF, title: "PDF 대조")) }
        return out
    }
}

/// How far the translation is, with the button that fits the moment. Passing messages take its place.
struct StatusStrip: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var accounts: AccountsModel
    let showsTitle: Bool

    var body: some View {
        let entry = store.selectedEntry
        // A translation stopped because nobody is signed in to the engine: say so until that is settled.
        let account = store.engineAccount
        let signedOut = accounts.refused.contains(account) && !store.isTranslatingSelected
        let pause = store.isTranslatingSelected ? store.callPause : nil
        let stopped = entry.map { store.rowNote($0) != nil && !store.isTranslatingSelected } ?? false
        HStack(spacing: 9) {
            if let entry { Circle().fill(signedOut || stopped || pause != nil ? PL.warn : color(entry)).frame(width: 7, height: 7) }
            if let pause {
                Text(AppStore.waitText(pause)).foregroundStyle(PL.warn).monospacedDigit().layoutPriority(1).help(pause.detail)
            } else if let message = store.statusMessage {
                Text(message).foregroundStyle(PL.text2).help(message)
            } else if signedOut {
                Text("\(account.displayName) 로그인이 필요합니다").foregroundStyle(PL.warn).layoutPriority(1)
            } else if let entry {
                Text(store.rowNote(entry) ?? text(entry)).monospacedDigit().layoutPriority(1).help(entry.progressText)
            }
            if signedOut {
                Button("로그인") { store.openAccounts(signIn: account) }
                    .buttonStyle(PlainCardStyle(height: 26)).fixedSize()
                    .help("브라우저에서 \(account.displayName)에 로그인합니다")
            }
            if let entry {
                if store.renderingIDs.contains(entry.id) {
                    ProgressView().controlSize(.mini)
                    if store.statusMessage == nil { Text("번역 PDF 만드는 중").layoutPriority(1) }
                }
                if pause != nil {
                    Button("지금 시도") { store.tryCallsNow() }
                        .buttonStyle(PlainCardStyle(height: 26)).fixedSize()
                        .help("기다리지 않고 바로 불러 봅니다")
                }
                if store.isTranslatingSelected {
                    Button("번역 취소") { store.cancelSelected() }
                        .buttonStyle(PlainCardStyle(height: 26)).fixedSize()
                } else if entry.status == .ready, entry.done < entry.total || entry.total == 0 {
                    Button(entry.done == 0 ? "번역 시작" : "이어서 번역") { store.translateSelected() }
                        .buttonStyle(PlainCardStyle(height: 26)).fixedSize()
                        .help("번역 시작 또는 재개 (⇧⌘T)")
                }
                if !store.isTranslatingSelected, !signedOut, entry.failed > 0 || stopped { FailureReasonsButton(id: entry.id) }
                if showsTitle, store.statusMessage == nil, pause == nil {
                    Text(entry.title).foregroundStyle(PL.subtle).truncationMode(.tail).padding(.leading, 4).help(entry.title)
                }
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(PL.muted)
        .lineLimit(1)
        .animation(.easeOut(duration: 0.15), value: store.statusMessage)
        .gesture(WindowDragGesture())
    }

    private func text(_ e: LibraryEntry) -> String {
        if case .failed = e.status { return "가져오지 못함" }
        if e.status == .ready, e.total > 0, e.done == e.total { return "번역 완료 \(e.done)/\(e.total)" }
        return e.progressText
    }

    private func color(_ e: LibraryEntry) -> Color {
        switch e.status {
        case .failed: return PL.bad
        case .importing, .translating: return PL.accent
        case .ready: return e.failed > 0 ? PL.warn : e.total > 0 && e.done == e.total ? PL.good : PL.subtle
        }
    }
}

struct ActionStrip: View {
    @EnvironmentObject var store: AppStore
    let showsAdd: Bool

    var body: some View {
        HStack(spacing: 4) {
            if showsAdd {
                Button { store.showAddSheet = true } label: { Label("논문 추가", systemImage: "plus") }
                    .help("논문 추가 (⌘N)")
            }
            EngineMenu()
            ViewMenu()
            if store.selectedPDFURL != nil, store.readerMode != .layoutPDF {
                Button { store.pdfPanelVisible.toggle() } label: { Label("원본 PDF", systemImage: "doc.richtext") }
                    .buttonStyle(IconStyle(on: store.pdfPanelVisible))
                    .help("원본 PDF 옆에 두기 (⇧⌘P)")
            }
            Button { store.exportSelected() } label: { Label("Vault로 내보내기", systemImage: "square.and.arrow.up") }
                .disabled(store.selectedID == nil)
                .help("Obsidian vault로 내보내기 (⇧⌘E)")
            Button { store.togglePanel() } label: { Label("메모와 질문", systemImage: "sidebar.right") }
                .buttonStyle(IconStyle(on: store.panelVisible))
                .help("메모와 질문 (⌥⌘0)")
        }
        .buttonStyle(IconStyle())
        .fixedSize()
    }
}

/// Text size and light or dark.
struct ViewMenu: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        // Web pages and PDFs keep their own text size.
        let fixed = store.selectedID == nil || store.selectedIsWeb || store.readerMode == .layoutPDF
        Menu {
            Section("글자 크기 \(store.settings.fontSize)") {
                Button("크게") { store.adjustFontSize(1) }.disabled(fixed)
                Button("작게") { store.adjustFontSize(-1) }.disabled(fixed)
            }
            Picker("화면 색", selection: Binding(get: { store.settings.theme }, set: { store.settings.theme = $0; store.applyTheme() })) {
                Text("시스템").tag("auto")
                Text("라이트").tag("light")
                Text("다크").tag("dark")
            }
            .pickerStyle(.inline)
            Picker("본문 글꼴", selection: Binding(get: { store.settings.readerFont }, set: { store.setReaderFont($0) })) {
                Text("명조").tag("serif")
                Text("고딕").tag("sans")
            }
            .pickerStyle(.inline)
            .disabled(fixed)
        } label: {
            Label("글자와 화면", systemImage: "textformat.size")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(IconStyle())
        .help("글자 크기 (⌘+, ⌘-), 화면 색, 본문 글꼴")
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
                    if case .failed = store.selectedEntry?.status {} else { ProgressView() }
                    Text(store.selectedEntry?.progressText ?? "").foregroundStyle(PL.muted).multilineTextAlignment(.center).padding(.horizontal, 40)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if store.readerMode == .layoutPDF, let id = store.selectedID, let original = store.selectedPDFURL,
                  let translated = store.translatedPDFURL(for: id) {
            LayoutPDFView(originalURL: original, translatedURL: translated, index: store.layoutIndexes[id] ?? store.layoutIndex(for: id),
                          reloadToken: store.layoutReloadToken, model: store.layoutModel(for: id), marks: store.marks(for: id), jump: store.layoutJump,
                          title: store.document(for: id)?.paper.title.id ?? "", bookmark: store.bookmarkLine(for: id))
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
        VStack(spacing: 0) {
            Text("읽을 논문을 넣어 주세요")
                .font(.system(size: 26, weight: .semibold)).tracking(-0.7)
                .foregroundStyle(PL.text)
            Text("arXiv 논문, 웹 페이지, PDF를 번역해 원문과 나란히 읽습니다.")
                .font(.system(size: 14)).foregroundStyle(PL.muted)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 14) {
                kind("doc.text", "arXiv 링크나 번호", "구조를 읽어 문단별로 정리한 번역 화면")
                kind("globe", "웹 페이지 링크", "원래 화면 그대로, 글자만 번역")
                kind("doc.richtext", "PDF 파일", "원본 배치를 지킨 번역 PDF")
            }
            .padding(18)
            .frame(width: 360, alignment: .leading)
            .card()
            .padding(.vertical, 24)
            Button { store.showAddSheet = true } label: {
                Label("논문 추가", systemImage: "plus").padding(.horizontal, 18)
            }
            .buttonStyle(GlossyStyle(height: 38, radius: 11))
            .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PL.sheet)
    }

    private func kind(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(PL.text2).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(PL.text)
                Text(text).font(.system(size: 12)).foregroundStyle(PL.muted)
            }
        }
    }
}

struct AddPaperSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("논문 추가").font(.system(size: 17, weight: .semibold)).tracking(-0.3).foregroundStyle(PL.text)
            Text("arXiv 링크나 번호, 웹 페이지 링크, PDF 링크나 파일 경로를 넣으세요.")
                .font(.system(size: 12.5)).foregroundStyle(PL.muted).padding(.top, 5)
            TextField("", text: $input, prompt: Text("예: 2404.16130").foregroundStyle(PL.subtle))
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(PL.text)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .nested(inner: 11, pad: 4)
                .onSubmit(submit)
                .padding(.top, 14)
            Toggle("PDF는 원본 배치를 지켜 번역 PDF로 만들기", isOn: $store.settings.pdfLayoutMode)
                .font(.system(size: 12.5)).foregroundStyle(PL.text2)
                .padding(.top, 14)
            HStack(spacing: 8) {
                Button("PDF 파일 선택...") { choosePDF() }.buttonStyle(PlainCardStyle())
                Spacer()
                Button("취소") { dismiss() }.buttonStyle(PlainCardStyle()).keyboardShortcut(.cancelAction)
                Button { submit() } label: { Text("추가").padding(.horizontal, 18) }
                    .buttonStyle(GlossyStyle(height: 32)).keyboardShortcut(.defaultAction)
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 20)
        }
        .frame(width: 480)
        .padding(22)
        .background(PL.chrome)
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
            Section(store.engineLabel) {}
            Picker("엔진", selection: $store.settings.providerID) {
                Text("Claude CLI").tag("claude-cli")
                Text("Codex CLI").tag("codex-cli")
            }
            if store.settings.providerID == "codex-cli" {
                let list = store.modelLists[.gpt]
                Picker("모델", selection: $store.settings.codexModel) { ModelChoices(list: list, chosen: store.settings.codexModel) }
                Picker("Reasoning", selection: $store.settings.codexEffort) {
                    EffortChoices(list: list, model: store.settings.codexModel, chosen: store.settings.codexEffort)
                }
            } else {
                Picker("모델", selection: $store.settings.claudeModel) {
                    ModelChoices(list: store.modelLists[.claude], chosen: store.settings.claudeModel, allowsDefault: false)
                }
            }
            Divider()
            Button("현재 설정으로 다시 번역...") { store.retranslateSelected() }
                .disabled(store.selectedID == nil || store.isTranslatingSelected)
            Button("계정 로그인...") { store.openAccounts() }
            SettingsLink { Text("설정...") }
        } label: {
            Label("번역 엔진", systemImage: "cpu")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(IconStyle())
        .help("번역 엔진과 모델 (지금 \(store.engineLabel)). 바꾸면 바로 저장되고 다음 묶음부터 적용됩니다.")
    }
}
