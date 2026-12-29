import SwiftUI
import AppKit
import PaperLensCore

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @State private var showOtherProviders = false

    var body: some View {
        Form {
            Section("번역 엔진") {
                Picker("엔진", selection: $store.settings.providerID) {
                    Text("Claude CLI").tag("claude-cli")
                    Text("Codex CLI").tag("codex-cli")
                }
                if store.settings.providerID == "claude-cli" {
                    ModelPicker(title: "모델", account: .claude, model: $store.settings.claudeModel, allowsDefault: false, showsSource: true)
                } else {
                    codexModelRows
                }
                Stepper("논문 하나당 동시 호출 수: \(store.settings.concurrency)", value: $store.settings.concurrency, in: 1...6)
                Text("여러 편을 함께 번역하면 먼저 시작한 논문부터, 모두 합쳐 \(AppStore.callLimit)개까지 부릅니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper("호출 제한 시간: \(store.settings.timeoutSeconds)초", value: $store.settings.timeoutSeconds, in: 60...900, step: 30)
            }

            Section("계정") {
                ForEach(CLIAccount.allCases) { AccountRow(accounts: store.accounts, account: $0) }
                Text("로그인은 브라우저에서 이루어지고, 비밀번호는 PaperLens에 저장되지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("CLI 경로 (비우면 자동 탐지)") {
                TextField("claude 실행 파일", text: $store.settings.claudePath, prompt: Text("~/.local/bin/claude"))
                TextField("codex 실행 파일", text: $store.settings.codexPath, prompt: Text("/opt/homebrew/bin/codex"))
                HStack {
                    Button("상태 확인") { store.checkHealth(); store.accounts.refresh() }.disabled(store.checkingHealth)
                    if store.checkingHealth { ProgressView().controlSize(.small) }
                }
                ForEach(store.health.sorted(by: { $0.key < $1.key }), id: \.key) { key, h in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(key): \(h.installed ? "설치됨" : "없음") \(h.version ?? "")")
                            .font(.callout)
                        if let path = h.executablePath { Text(path).font(.caption).foregroundStyle(.secondary) }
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
                Picker("본문 글꼴", selection: Binding(get: { store.settings.readerFont }, set: { store.setReaderFont($0) })) {
                    Text("명조").tag("serif"); Text("고딕").tag("sans")
                }
                Picker("테마", selection: Binding(
                    get: { store.settings.theme },
                    set: { store.settings.theme = $0; store.applyTheme() })) {
                    Text("시스템").tag("auto"); Text("라이트").tag("light"); Text("다크").tag("dark")
                }
            }

            Section("질문 (메모와 질문 패널)") {
                Picker("답하는 에이전트", selection: $store.settings.askAgent) {
                    ForEach(AskAgent.allCases, id: \.rawValue) { Text($0.displayName).tag($0.rawValue) }
                }
                ModelPicker(title: "Claude 모델", account: .claude, model: $store.settings.askClaudeModel)
                askEffortRow("Claude effort", .claude, $store.settings.askClaudeEffort)
                ModelPicker(title: "Codex 모델", account: .gpt, model: $store.settings.askCodexModel)
                askEffortRow("Codex effort", .codex, $store.settings.askCodexEffort)
                ModelPicker(title: "Antigravity 모델", account: .gemini, model: $store.settings.askAntigravityModel)
                Text("번역 엔진과 따로 고릅니다. 패널의 질문 칸에서도 모델과 effort를 바꿀 수 있습니다. Antigravity는 모델 이름에 effort가 들어 있습니다.")
                    .font(.callout).foregroundStyle(.secondary)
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
        .onAppear { store.refreshModels(force: true); store.accounts.refresh() }
    }

    private func askEffortRow(_ title: String, _ agent: AskAgent, _ effort: Binding<String>) -> some View {
        Picker(title, selection: effort) {
            EffortChoices(list: store.modelLists[agent.account], model: store.askModel(of: agent), chosen: effort.wrappedValue)
        }
    }

    @ViewBuilder
    private var codexModelRows: some View {
        let list = store.modelLists[.gpt]
        let others = (list?.models ?? []).filter { $0.group != nil }
        ModelPicker(title: "모델", account: .gpt, model: $store.settings.codexModel, otherProviders: showOtherProviders, showsSource: true)
        if !others.isEmpty {
            Toggle("다른 제공자 모델도 목록에 표시 (\(Set(others.compactMap(\.group)).sorted().joined(separator: ", ")), \(others.count)개)", isOn: $showOtherProviders)
        }
        Picker("Reasoning", selection: $store.settings.codexEffort) {
            EffortChoices(list: list, model: store.settings.codexModel, chosen: store.settings.codexEffort)
        }
    }

    private func chooseVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        if panel.runModal() == .OK, let url = panel.url { store.settings.vaultPath = url.path }
    }
}
