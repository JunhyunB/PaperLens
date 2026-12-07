import SwiftUI
import AppKit
import PaperLensCore

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @State private var showOtherCodexGroups = false

    private static let customTag = "__custom__"

    var body: some View {
        Form {
            Section("번역 엔진") {
                Picker("엔진", selection: $store.settings.providerID) {
                    Text("Claude CLI").tag("claude-cli")
                    Text("Codex CLI").tag("codex-cli")
                }
                if store.settings.providerID == "claude-cli" {
                    claudeModelRows
                } else {
                    codexModelRows
                }
                Stepper("동시 호출 수: \(store.settings.concurrency)", value: $store.settings.concurrency, in: 1...6)
                Stepper("호출 제한 시간: \(store.settings.timeoutSeconds)초", value: $store.settings.timeoutSeconds, in: 60...900, step: 30)
            }

            Section("CLI 경로 (비우면 자동 탐지)") {
                TextField("claude 실행 파일", text: $store.settings.claudePath, prompt: Text("~/.local/bin/claude"))
                TextField("codex 실행 파일", text: $store.settings.codexPath, prompt: Text("/opt/homebrew/bin/codex"))
                HStack {
                    Button("상태 확인") { store.checkHealth() }.disabled(store.checkingHealth)
                    if store.checkingHealth { ProgressView().controlSize(.small) }
                }
                ForEach(store.health.sorted(by: { $0.key < $1.key }), id: \.key) { key, h in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(key): \(h.installed ? "설치됨" : "없음") \(h.version ?? "")")
                            .font(.callout)
                        if let path = h.executablePath { Text(path).font(.caption).foregroundStyle(.secondary) }
                        if let auth = h.authenticated { Text(auth ? "로그인됨" : "로그인 필요").font(.caption).foregroundStyle(auth ? Color.secondary : Color.red) }
                    }
                }
            }

            Section("Obsidian vault") {
                HStack {
                    TextField("vault 루트", text: $store.settings.vaultPath)
                    Button("선택...") { chooseVault() }
                }
                TextField("새 논문 노트 폴더", text: $store.settings.inboxFolder, prompt: Text("10_INBOX"))
                TextField("번역본 폴더", text: $store.settings.translationsFolder, prompt: Text("11_Translations"))
                TextField("읽은 논문 노트 폴더", text: $store.settings.papersFolder, prompt: Text("15_Papers"))
                TextField("노트 템플릿 (vault 기준 경로, 비우면 기본)", text: $store.settings.templatePath)
                Toggle("번역이 끝나면 자동으로 내보내기 (논문 노트 + 번역본 폴더)", isOn: $store.settings.autoExport)
                Text("vault를 비우면 내보내지 않고 앱 안에서만 읽습니다.").font(.caption).foregroundStyle(.secondary)
            }

            Section("가져오기") {
                Toggle("가져온 뒤 바로 번역 시작", isOn: $store.settings.autoTranslate)
                Toggle("원본 PDF도 받기 (PDF 패널용)", isOn: $store.settings.downloadPDF)
                Toggle("PDF 폴백일 때 깨진 수식을 LLM으로 LaTeX 복원한 뒤 번역", isOn: $store.settings.restorePDFMath)
                Toggle("PDF 파일은 레이아웃 유지 모드로 가져오기 (원본 모양 그대로 번역 PDF 생성)", isOn: $store.settings.pdfLayoutMode)
            }

            Section("읽기") {
                Stepper("글자 크기: \(store.settings.fontSize)px", value: Binding(
                    get: { store.settings.fontSize },
                    set: { store.settings.fontSize = $0; store.reader.setFontSize($0) }), in: 12...28)
                Picker("테마", selection: Binding(
                    get: { store.settings.theme },
                    set: { store.settings.theme = $0; store.applyTheme() })) {
                    Text("시스템").tag("auto"); Text("라이트").tag("light"); Text("다크").tag("dark")
                }
            }

            Section("버전") {
                HStack {
                    Text("PaperLens \(UpdateChecker.versionLabel)")
                    Spacer()
                    Button("업데이트 확인...") { UpdateChecker.check(userInitiated: true) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 600)
        .padding(.vertical, 8)
        .onAppear { store.refreshModelCatalog() }
    }

    // MARK: - Claude models (built-in list + free entry)

    @ViewBuilder
    private var claudeModelRows: some View {
        let options = store.claudeModels
        let known = Set(options.map(\.id))
        let selection = Binding<String>(
            get: { known.contains(store.settings.claudeModel) ? store.settings.claudeModel : Self.customTag },
            set: { newValue in
                if newValue == Self.customTag {
                    if known.contains(store.settings.claudeModel) { store.settings.claudeModel = "" }
                } else {
                    store.settings.claudeModel = newValue
                }
            })
        Picker("모델", selection: selection) {
            Section("별칭 (항상 그 계열의 최신)") {
                ForEach(ModelCatalog.claudeAliases) { m in Text(label(m)).tag(m.id) }
            }
            Section("전체 이름") {
                ForEach(ModelCatalog.claudeKnownIDs) { m in Text(label(m)).tag(m.id) }
            }
            Divider()
            Text("직접 입력...").tag(Self.customTag)
        }
        if selection.wrappedValue == Self.customTag {
            TextField("모델 id", text: $store.settings.claudeModel, prompt: Text("claude-sonnet-5-5"))
        }
        Text("Claude CLI는 모델 목록 명령이 없어 내장 목록을 씁니다. 새 모델은 직접 입력으로 지정할 수 있습니다.")
            .font(.caption).foregroundStyle(.secondary)
    }

    // MARK: - Codex models (live from ~/.codex/models_cache.json)

    @ViewBuilder
    private var codexModelRows: some View {
        let catalog = store.codexCatalog
        let allModels = catalog?.models ?? []
        let otherGroups = Array(Set(allModels.map(\.group)).subtracting(["codex"])).sorted()
        let models = allModels.filter { $0.group == "codex" || showOtherCodexGroups || $0.id == store.settings.codexModel }
        let known = Set(models.map(\.id)).union([""])
        let selection = Binding<String>(
            get: { known.contains(store.settings.codexModel) ? store.settings.codexModel : Self.customTag },
            set: { newValue in
                if newValue == Self.customTag {
                    if known.contains(store.settings.codexModel) { store.settings.codexModel = "custom-model" }
                } else {
                    store.settings.codexModel = newValue
                    if let m = models.first(where: { $0.id == newValue }), !m.efforts.contains(store.settings.codexEffort) {
                        store.settings.codexEffort = m.efforts.contains("low") ? "low" : (m.defaultEffort ?? "")
                    }
                }
            })
        HStack {
            Picker("모델", selection: selection) {
                Text("CLI 기본값" + (catalog?.defaultModel.map { " (\($0))" } ?? "")).tag("")
                let native = models.filter { $0.group == "codex" }
                if !native.isEmpty {
                    Divider()
                    ForEach(native) { m in Text(label(m)).tag(m.id) }
                }
                ForEach(otherGroups, id: \.self) { group in
                    let items = models.filter { $0.group == group }
                    if !items.isEmpty {
                        Section(group) {
                            ForEach(items) { m in Text(label(m)).tag(m.id) }
                        }
                    }
                }
                Divider()
                Text("직접 입력...").tag(Self.customTag)
            }
            Button {
                store.refreshModelCatalog()
            } label: { Image(systemName: "arrow.clockwise") }
            .help("목록 새로고침 (codex가 마지막으로 받아온 모델 목록을 다시 읽음)")
        }
        if selection.wrappedValue == Self.customTag {
            TextField("모델 id", text: $store.settings.codexModel)
        }
        if !otherGroups.isEmpty {
            let count = allModels.filter { $0.group != "codex" }.count
            Toggle("다른 제공자 모델도 목록에 표시 (\(otherGroups.joined(separator: ", ")), \(count)개)", isOn: $showOtherCodexGroups)
        }
        if let m = models.first(where: { $0.id == store.settings.codexModel }), let d = m.description {
            Text(d).font(.caption).foregroundStyle(.secondary)
        }

        let effortChoices: [String] = {
            if let m = models.first(where: { $0.id == store.settings.codexModel }), !m.efforts.isEmpty { return m.efforts }
            return ["low", "medium", "high", "xhigh"]
        }()
        Picker("Reasoning", selection: $store.settings.codexEffort) {
            Text("CLI 기본값" + (catalog?.defaultEffort.map { " (\($0))" } ?? "")).tag("")
            Divider()
            ForEach(effortChoices, id: \.self) { Text($0).tag($0) }
        }
        if let catalog {
            if let error = catalog.error {
                Text(error).font(.caption).foregroundStyle(.orange)
            } else {
                Text("목록 출처: \(catalog.sourcePath)" + (catalog.fetchedAt.map { " (codex 갱신 \($0))" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func label(_ m: ModelOption) -> String { m.id }

    private func chooseVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        if panel.runModal() == .OK, let url = panel.url { store.settings.vaultPath = url.path }
    }
}
