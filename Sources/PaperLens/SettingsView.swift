import SwiftUI
import AppKit
import PaperLensCore

struct SettingsView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Form {
            Section("번역 엔진") {
                Picker("엔진", selection: $store.settings.providerID) {
                    Text("Claude CLI").tag("claude-cli")
                    Text("Codex CLI").tag("codex-cli")
                }
                if store.settings.providerID == "claude-cli" {
                    TextField("Claude 모델 (sonnet, opus, haiku 또는 전체 이름)", text: $store.settings.claudeModel)
                } else {
                    TextField("Codex 모델 (비우면 CLI 기본값)", text: $store.settings.codexModel)
                    Picker("Codex reasoning", selection: $store.settings.codexEffort) {
                        Text("low").tag("low"); Text("medium").tag("medium"); Text("high").tag("high"); Text("CLI 기본").tag("")
                    }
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
                Toggle("번역이 끝나면 자동으로 내보내기 (10_INBOX 노트 + 11_Translations)", isOn: $store.settings.autoExport)
            }

            Section("가져오기") {
                Toggle("가져온 뒤 바로 번역 시작", isOn: $store.settings.autoTranslate)
                Toggle("원본 PDF도 받기 (PDF 패널용)", isOn: $store.settings.downloadPDF)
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
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .padding(.vertical, 8)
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
