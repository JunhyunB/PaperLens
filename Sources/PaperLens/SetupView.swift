import SwiftUI
import PaperLensCore

/// First-run setup: the two languages, who translates, and where the paper files go. Every choice counts at
/// once and has a value to start with. Shown once; reopened from the app menu.
struct SetupView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Welcome to PaperLens")).font(.system(size: 20, weight: .semibold)).tracking(-0.4).foregroundStyle(PL.text)
            Text(L("You can change all of this later in the settings (⌘,)."))
                .font(.system(size: 12.5)).foregroundStyle(PL.muted).padding(.top, 5).padding(.bottom, 14)
            AppLanguageSetting()
            TargetLanguageSetting()
            TranslatorSetting()
            FilesSetting().padding(.top, 6)
            HStack {
                Spacer()
                Button { finish() } label: { Text(L("Start")).padding(.horizontal, 22) }
                    .buttonStyle(GlossyStyle(height: 34))
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.settings.keepFiles == "obsidian" && store.settings.vaultPath.isEmpty)
            }
            .padding(.top, 18)
        }
        .frame(width: 500)
        .padding(26)
        .background(PL.sheet)
        .onAppear {
            store.accounts.refresh()
            store.refreshModels()
            // PAPERLENS_SETUP_PROBE=folder|obsidian|app: log what the sheet shows, then press the button with that choice (tests).
            if let probe = ProcessInfo.processInfo.environment["PAPERLENS_SETUP_PROBE"] {
                let s = store.settings
                NSLog("PLSETUP shown ui=%@ to=%@ keep=%@ folder=%@ vault=%@", s.uiLanguage, s.targetLanguage, s.keepFiles, s.filesFolder, s.vaultPath)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    store.settings.keepFiles = probe
                    finish()
                    NSLog("PLSETUP finished keep=%@ saves=%d", store.settings.keepFiles, store.savesFiles ? 1 : 0)
                }
            }
        }
    }

    private func finish() {
        store.settings.setupDone = true
        store.showSetup = false
    }
}
