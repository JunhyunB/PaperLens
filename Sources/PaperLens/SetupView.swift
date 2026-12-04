import SwiftUI
import AppKit
import PaperLensCore

/// First-run setup: translation engine, and where finished translations go (an Obsidian vault with
/// chosen folder names, or nowhere outside the app). Shown once; reopened from the app menu.
struct SetupView: View {
    @EnvironmentObject var store: AppStore
    @State private var draft = AppSettings()
    @State private var useVault = true
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("PaperLens 시작하기").font(.title2.bold())
                Text("번역에 쓸 엔진과 번역본을 둘 곳을 정합니다. 나중에 설정(⌘,)에서 언제든 바꿀 수 있습니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding([.top, .horizontal], 20)
            .padding(.bottom, 8)

            Form {
                Section("번역 엔진") {
                    Picker("엔진", selection: $draft.providerID) {
                        Text("Claude CLI").tag("claude-cli")
                        Text("Codex CLI").tag("codex-cli")
                    }
                    engineStatus
                }

                Section("번역본을 둘 곳") {
                    Picker("", selection: $useVault) {
                        Text("Obsidian vault에 노트로 정리").tag(true)
                        Text("Obsidian 안 씀 (앱 안에서만 읽기)").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()

                    if useVault {
                        HStack {
                            TextField("vault 폴더", text: $draft.vaultPath, prompt: Text("vault 폴더를 고르세요"))
                            Menu("선택") {
                                let known = AppSettings.knownObsidianVaults()
                                if !known.isEmpty {
                                    Section("Obsidian이 아는 vault") {
                                        ForEach(known, id: \.self) { path in
                                            Button((path as NSString).lastPathComponent + "  (" + abbreviate(path) + ")") { draft.vaultPath = path }
                                        }
                                    }
                                }
                                Button("다른 폴더 고르기...") { chooseVault() }
                            }
                            .fixedSize()
                        }
                        TextField("새 논문 노트 폴더", text: $draft.inboxFolder, prompt: Text("10_INBOX"))
                        TextField("번역본 폴더", text: $draft.translationsFolder, prompt: Text("11_Translations"))
                        TextField("읽은 논문 노트 폴더", text: $draft.papersFolder, prompt: Text("15_Papers"))
                        HStack {
                            TextField("노트 템플릿 (비우면 기본)", text: $draft.templatePath, prompt: Text("비우면 기본 템플릿"))
                            Button("선택...") { chooseTemplate() }.disabled(draft.vaultPath.isEmpty)
                        }
                        Toggle("번역이 끝나면 자동으로 vault에 내보내기", isOn: $draft.autoExport)
                        preview
                    } else {
                        Text("번역본은 앱 라이브러리(~/Library/Application Support/PaperLens)에만 저장됩니다. 나중에 vault를 지정하면 그때부터 내보낼 수 있습니다.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("나중에") { finish(apply: false) }
                Spacer()
                Button("시작") { finish(apply: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(useVault && draft.vaultPath.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 600)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            draft = store.settings
            if draft.vaultPath.isEmpty { draft.vaultPath = AppSettings.defaultVaultPath() }
            useVault = !draft.vaultPath.isEmpty || store.settings.setupDone == false
            store.checkHealth()
            // PAPERLENS_SETUP_PROBE=vault|none: log what the sheet shows, then press 시작 with that choice (tests).
            if let probe = ProcessInfo.processInfo.environment["PAPERLENS_SETUP_PROBE"] {
                NSLog("PLSETUP shown vault=%@ inbox=%@ tr=%@ known=%d", draft.vaultPath, draft.inboxFolder, draft.translationsFolder, AppSettings.knownObsidianVaults().count)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if probe == "none" { useVault = false } else { draft.inboxFolder = "Inbox/Papers"; draft.translationsFolder = "번역" }
                    finish(apply: true)
                    NSLog("PLSETUP finished vault=%@ inbox=%@ tr=%@ export=%d", store.settings.vaultPath, store.settings.inboxFolder, store.settings.translationsFolder, store.settings.vaultConfig == nil ? 0 : 1)
                }
            }
        }
    }

    @ViewBuilder
    private var engineStatus: some View {
        let key = draft.providerID == "codex-cli" ? "codex" : "claude"
        let h = store.health.first { $0.key.lowercased().contains(key) }?.value
        HStack(spacing: 6) {
            if store.checkingHealth && h == nil {
                ProgressView().controlSize(.small)
                Text("확인 중...").font(.caption).foregroundStyle(.secondary)
            } else if let h {
                if !h.installed {
                    Text("\(key) 명령을 찾지 못했습니다. 설치한 뒤 설정에서 경로를 지정하세요.").font(.caption).foregroundStyle(.red)
                } else if h.authenticated == false {
                    Text("설치됨 \(h.version ?? ""), 로그인이 필요합니다 (터미널에서 \(key) 실행).").font(.caption).foregroundStyle(.orange)
                } else {
                    Text("설치됨 \(h.version ?? "")").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("다시 확인") { store.checkHealth() }.controlSize(.small).disabled(store.checkingHealth)
        }
    }

    @ViewBuilder
    private var preview: some View {
        if !draft.vaultPath.isEmpty {
            let vault = (draft.vaultPath as NSString).lastPathComponent
            let inbox = folder(draft.inboxFolder, "10_INBOX")
            let tr = folder(draft.translationsFolder, "11_Translations")
            VStack(alignment: .leading, spacing: 2) {
                Text("예시").font(.caption.bold())
                Text("\(vault)/\(inbox)/논문 제목.md  (논문 노트)").font(.caption.monospaced())
                Text("\(vault)/\(tr)/논문 제목/번역.md  (번역본, 그림·PDF 포함)").font(.caption.monospaced())
                Text("폴더가 없으면 처음 내보낼 때 만듭니다.").font(.caption).foregroundStyle(.secondary)
            }
            .foregroundStyle(.secondary)
        }
    }

    private func folder(_ s: String, _ fallback: String) -> String {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return t.isEmpty ? fallback : t
    }

    private func abbreviate(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private func finish(apply: Bool) {
        var s = apply ? draft : store.settings
        if apply && !useVault { s.vaultPath = "" }
        s.setupDone = true
        store.settings = s
        store.showSetup = false
    }

    private func chooseVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "선택"
        if panel.runModal() == .OK, let url = panel.url { draft.vaultPath = url.path }
    }

    private func chooseTemplate() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        panel.directoryURL = URL(fileURLWithPath: (draft.vaultPath as NSString).expandingTildeInPath)
        panel.prompt = "선택"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let root = (draft.vaultPath as NSString).expandingTildeInPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        draft.templatePath = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : url.path
    }
}
