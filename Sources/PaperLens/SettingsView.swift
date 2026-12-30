import SwiftUI
import AppKit
import PaperLensCore

enum SettingsSection: String, CaseIterable, Identifiable {
    case translation, agent, display, files, advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .translation: return L("Translation")
        case .agent: return L("Agent")
        case .display: return L("Display")
        case .files: return L("Files")
        case .advanced: return L("Advanced")
        }
    }
}

struct SettingsJump: Equatable {
    var section: SettingsSection
    var number: Int
}

extension AppStore {
    /// Opens the settings window, or brings it to the front; `section` scrolls there.
    func openSettings(_ section: SettingsSection? = nil) {
        if let section { settingsJump = SettingsJump(section: section, number: nextJump()) }
        settingsWindow.show(beside: mainWindow)
    }
}

/// The settings in a window of their own: the paper stays in view and can be used meanwhile.
@MainActor
final class SettingsWindow {
    private(set) var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private static let place = "paperlens.settingsWindow"

    var isOpen: Bool { window != nil }

    func show(beside main: NSWindow?) {
        let window = window ?? make(over: main)
        // An app that was started in the background stays there.
        if NSApp.isActive { window.makeKeyAndOrderFront(nil) } else if let main { window.order(.above, relativeTo: main.windowNumber) } else { window.orderBack(nil) }
    }

    func close() { window?.close() }

    private func make(over main: NSWindow?) -> NSWindow {
        let size = NSSize(width: 760, height: 660)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.titlebarSeparatorStyle = .none
        w.minSize = NSSize(width: 640, height: 420)
        w.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        w.contentView = NSHostingView(rootView: Content().environmentObject(AppStore.shared))
        // Where it was the last time, else over the middle of the app's window.
        if let kept = AppSettings.defaults.string(forKey: Self.place) { w.setFrame(from: kept) } else if let main {
            w.setFrameOrigin(NSPoint(x: main.frame.midX - w.frame.width / 2, y: main.frame.midY - w.frame.height / 2))
        } else { w.center() }
        window = w
        func on(_ object: NSWindow, _ work: @escaping @MainActor (SettingsWindow) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: object, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { work(self) } }
            })
        }
        on(w) { s in
            AppSettings.defaults.set(s.window?.frameDescriptor, forKey: Self.place)
            s.observers.forEach(NotificationCenter.default.removeObserver)
            s.observers = []
            s.window = nil
        }
        // The app ends with its main window; the settings alone must not keep it running.
        if let main { on(main) { $0.close() } }
        return w
    }

    private struct Content: View {
        @EnvironmentObject var store: AppStore

        var body: some View {
            SettingsScreen()
                .environment(\.locale, UILanguage.current.locale)
                .ignoresSafeArea()
                .onChange(of: store.settings.uiLanguage, initial: true) { store.settingsWindow.window?.title = L("Settings") }
        }
    }
}

/// The contents on the left, and one sheet with everything.
struct SettingsScreen: View {
    @EnvironmentObject var store: AppStore
    /// The section at the top of the page.
    @State private var section = SettingsSection.translation
    /// While the page glides to a section, the ones it passes are not marked.
    @State private var glidingUntil = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ScrollViewReader { proxy in
            HStack(spacing: 0) {
                contents { go($0, proxy) }.frame(width: 186)
                page
                    .background(PL.sheet)
                    .clipShape(RoundedRectangle(cornerRadius: PL.sheetRadius))
                    .overlay(RoundedRectangle(cornerRadius: PL.sheetRadius).strokeBorder(PL.rim))
                    .background(RoundedRectangle(cornerRadius: PL.sheetRadius).fill(PL.sheet).shadow(color: .black.opacity(0.05), radius: 5, y: 2))
                    .padding([.top, .bottom, .trailing], PL.gap)
            }
            .onAppear { if let jump = store.settingsJump { store.settingsJump = nil; DispatchQueue.main.async { go(jump.section, proxy) } } }
            .onChange(of: store.settingsJump) { _, jump in if let jump { store.settingsJump = nil; go(jump.section, proxy) } }
        }
        .background { PL.chrome; WindowDragArea() }
        .background { Button("") { store.settingsWindow.close() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
        .onAppear { store.refreshModels(force: true); store.accounts.refresh(); store.checkHealth() }
    }

    private func go(_ s: SettingsSection, _ proxy: ScrollViewProxy) {
        section = s
        glidingUntil = Date().addingTimeInterval(0.6)
        withAnimation(still ? nil : .smooth(duration: 0.35)) { proxy.scrollTo(s == .translation ? Self.top : s.id, anchor: .top) }
    }

    // MARK: Contents

    private func contents(_ go: @escaping (SettingsSection) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Settings")).font(.system(size: 15, weight: .semibold)).foregroundStyle(PL.text)
                .padding(.leading, 22).padding(.top, 6).padding(.bottom, 14)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(SettingsSection.allCases) { s in ContentsRow(title: s.title, on: s == section) { go(s) } }
            }
            .padding(.leading, 22)
            Spacer(minLength: 0)
            VersionNote().padding(.leading, 22).padding(.trailing, 8).padding(.bottom, 20)
        }
        .padding(.top, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: Page

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 40).id(Self.top)
                ForEach(SettingsSection.allCases) { s in
                    VStack(alignment: .leading, spacing: 0) {
                        if s != .translation { Rectangle().fill(PL.line).frame(height: 1).padding(.bottom, 32) }
                        Text(s.title).font(.system(size: 18, weight: .semibold)).foregroundStyle(PL.text).padding(.bottom, 8)
                            .accessibilityAddTraits(.isHeader)
                        fields(of: s)
                    }
                    .padding(.bottom, 32)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < 150 } action: { tops[s] = $0; follow() }
                    .id(s.id)
                }
            }
            .frame(maxWidth: 480)
            .padding(.bottom, 150)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height > $0.contentSize.height - 4 } action: { _, now in atEnd = now; follow() }
    }

    private static let top = "top"
    @State private var tops: [SettingsSection: Bool] = [:]
    @State private var atEnd = false

    private func follow() {
        guard Date() > glidingUntil else { return }
        section = atEnd ? .advanced : SettingsSection.allCases.last { tops[$0] == true } ?? .translation
    }

    @ViewBuilder
    private func fields(of s: SettingsSection) -> some View {
        switch s {
        case .translation: translation
        case .agent: agent
        case .display: display
        case .files: FilesSetting()
        case .advanced: AdvancedSettings()
        }
    }

    @ViewBuilder
    private var translation: some View {
        TargetLanguageSetting()
        TranslatorSetting()
        Color.clear.frame(height: 14)
        SettingToggle(title: L("Start translating as soon as a paper is added"), on: $store.settings.autoTranslate)
        SettingToggle(title: L("Keep the original look of PDFs"), on: $store.settings.pdfLayoutMode)
        SettingToggle(title: L("Repair broken formulas in PDFs first"), on: $store.settings.restorePDFMath)
        SettingToggle(title: L("Download the original PDF too"), on: $store.settings.downloadPDF)
    }

    @ViewBuilder
    private var agent: some View {
        let agent = store.askAgent, model = store.askModel(of: agent), list = store.modelLists[agent.account]
        Text(L("Answers your questions while you read")).font(.system(size: 13)).foregroundStyle(PL.text).padding(.top, 9).padding(.bottom, 8)
        AgentCards(agents: AskAgent.allCases, selection: agent) { store.chooseToAsk($0, model: store.askModel(of: $0)) }
        ModelRow(agent: agent, sections: store.askSections(agent), model: Binding(get: { model }, set: { store.chooseToAsk(agent, model: $0) }),
                 effort: store.askEffort(of: agent),
                 efforts: agent == .antigravity ? EffortNames.all(list?.efforts(for: model) ?? [], chosen: "")
                    : EffortNames.withDefault(list, model: model, chosen: store.askEffort(of: agent), tool: agent.displayName)) { store.chooseAskEffort($0, of: agent) }
    }

    @ViewBuilder
    private var display: some View {
        AppLanguageSetting()
        SettingRow(title: L("Theme")) {
            Segments(items: [("auto", L("System")), ("light", L("Light")), ("dark", L("Dark"))], selection: store.settings.theme) { store.settings.theme = $0; store.applyTheme() }
        }
        Color.clear.frame(height: 22)
        SettingRow(title: L("Typeface")) {
            Segments(items: [("serif", L("Serif")), ("sans", L("Sans"))], selection: store.settings.readerFont) { store.setReaderFont($0) }
        }
        SettingRow(title: L("Text size")) {
            Slider(value: Binding(get: { Double(store.settings.fontSize) }, set: { store.setFontSize(Int($0.rounded())) }), in: 12...28)
                .controlSize(.small).tint(PL.accent).frame(width: 130).accessibilityLabel(L("Text size"))
            Text("\(store.settings.fontSize) px").font(.system(size: 13)).monospacedDigit().foregroundStyle(PL.text2).frame(width: 38, alignment: .trailing)
        }
        ReaderSample(language: store.settings.language, serif: store.settings.readerFont == "serif", size: CGFloat(store.settings.fontSize), fonts: store.readerDirectory)
            .padding(.vertical, 8)
    }
}

private struct ContentsRow: View {
    let title: String
    let on: Bool
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(on || over ? PL.text : PL.muted)
                .padding(.leading, 12).frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                .overlay(alignment: .leading) { Rectangle().fill(on ? PL.accent : PL.line).frame(width: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Languages

/// What papers are translated into from now on.
struct TargetLanguageSetting: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let language = store.settings.language
        SettingRow(title: L("Translation language"), note: L("For papers you translate from now on")) {
            HStack(spacing: 7) {
                if language.isBeta {
                    Text(L("Beta")).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(PL.warn)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(PL.warn.opacity(0.13)))
                        .help(L("Tried on a few papers only so far"))
                }
                Text(L("English →")).font(.system(size: 13)).foregroundStyle(PL.muted).fixedSize()
                ChoiceMenu(value: language.name) {
                    Picker(L("Translation language"), selection: $store.settings.targetLanguage) {
                        ForEach(TargetLanguage.allCases) { Text($0.menuName).tag($0.rawValue) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                .accessibilityLabel(L("Translation language"))
            }
        }
    }
}

struct AppLanguageSetting: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        SettingRow(title: L("App language")) {
            ChoiceMenu(value: UILanguage(rawValue: store.settings.uiLanguage)?.name ?? "English") {
                Picker(L("App language"), selection: $store.settings.uiLanguage) {
                    ForEach(UILanguage.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
            .accessibilityLabel(L("App language"))
        }
    }
}

// MARK: - Sample

/// A few lines in the letters of the reader page. The box keeps its height; what does not fit fades out.
struct ReaderSample: View {
    let language: TargetLanguage
    let serif: Bool
    let size: CGFloat
    /// The folder of the reader page, with its fonts.
    let fonts: URL?

    var body: some View {
        let font = ReaderLetters.font(language, serif: serif, size: size, page: fonts)
        Text(language.sample)
            .font(Font(font as CTFont)).foregroundStyle(PL.text)
            .lineSpacing(max(0, size * 1.7 - (font.ascender - font.descender + font.leading)))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 15).padding(.vertical, 13)
            .frame(height: 148, alignment: .top)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.78), .init(color: .clear, location: 0.98)], startPoint: .top, endPoint: .bottom))
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(PL.chrome))
            .clipped()
            .environment(\.locale, Locale(identifier: language.rawValue))
            .accessibilityLabel(L("Sample text"))
    }
}

/// The fonts of reader.css for a language, for text drawn by the app itself.
enum ReaderLetters {
    static func font(_ language: TargetLanguage, serif: Bool, size: CGFloat, page: URL?) -> NSFont {
        var letters: [NSFontDescriptor] = []
        switch (language, serif) {
        case (.ko, true): letters = [korean(page)].compactMap { $0 }
        case (.ja, true): letters = [NSFontDescriptor(name: "HiraMinProN-W3", size: size)]
        case (.zhHans, true): letters = [NSFontDescriptor(name: "STSongti-SC-Regular", size: size)]
        case (.zhHant, true): letters = [NSFontDescriptor(name: "STSongti-TC-Regular", size: size)]
        case (.ja, false): letters = [NSFontDescriptor(name: "HiraginoSans-W3", size: size)]
        case (.zhHans, false): letters = [NSFontDescriptor(name: "PingFangSC-Regular", size: size)]
        case (.zhHant, false): letters = [NSFontDescriptor(name: "PingFangTC-Regular", size: size)]
        default: break
        }
        let latin = (serif ? NSFont(name: "STIXTwoText", size: size) : nil) ?? .systemFont(ofSize: size)
        guard !letters.isEmpty else { return latin }
        return NSFont(descriptor: latin.fontDescriptor.addingAttributes([.cascadeList: letters]), size: size) ?? latin
    }

    private static var found: [URL: NSFontDescriptor] = [:]

    /// Noto Serif KR comes with the reader page and is not installed on the Mac. One file holds all weights.
    private static func korean(_ page: URL?) -> NSFontDescriptor? {
        guard let url = page?.appendingPathComponent("fonts/NotoSerifKR-Regular.woff2") else { return nil }
        if let d = found[url] { return d }
        guard let d = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first else { return nil }
        let weight = 0x77676874 as CFNumber // 'wght'
        let regular = CTFontDescriptorCreateCopyWithVariation(d, weight, 400) as NSFontDescriptor
        found[url] = regular
        return regular
    }
}

private extension TargetLanguage {
    var sample: String {
        switch self {
        case .ko: return "attention(어텐션)은 문장의 모든 단어를 한 번에 살펴본다. 그래서 멀리 떨어진 단어 사이의 관계도 바로 찾는다. 문장이 길어도 앞에서 나온 말을 잊지 않고, 지금 읽는 단어와 관계가 깊은 곳에 더 무게를 둔다."
        case .ja: return "attention(注意機構)は文中のすべての単語を一度に見る。そのため、離れた単語どうしの関係もすぐに捉えられる。文が長くても前に出た語を忘れず、いま読んでいる語と関係の深い部分により大きな重みを置く。"
        case .zhHans: return "attention(注意力)会同时查看句子中的所有词，因此能直接找到相距很远的词之间的关系。即使句子很长，也不会忘记前面出现的词，并对与当前词关系更密切的部分赋予更大的权重。"
        case .zhHant: return "attention(注意力)會同時查看句子中的所有詞，因此能直接找到相距很遠的詞之間的關係。即使句子很長，也不會忘記前面出現的詞，並對與當前詞關係更密切的部分賦予更大的權重。"
        case .es: return "La atención mira todas las palabras de la frase a la vez, así que encuentra directamente la relación entre palabras lejanas. Aunque la frase sea larga, no olvida lo que apareció antes y da más peso a las partes más relacionadas con la palabra actual."
        case .fr: return "L’attention regarde tous les mots de la phrase à la fois et trouve donc directement le lien entre des mots éloignés. Même si la phrase est longue, elle n’oublie pas ce qui précède et accorde plus de poids aux parties les plus liées au mot en cours."
        case .de: return "Die Attention betrachtet alle Wörter des Satzes gleichzeitig und findet so direkt den Bezug zwischen weit entfernten Wörtern. Auch bei langen Sätzen geht nichts Früheres verloren, und Stellen mit engem Bezug zum aktuellen Wort erhalten mehr Gewicht."
        }
    }
}

// MARK: - Advanced

/// The version, and how newer ones get here.
private struct VersionNote: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var updates = UpdateChecker.state

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("PaperLens \(UpdateChecker.versionLabel)").foregroundStyle(PL.subtle)
            Button {
                if updates.waiting == nil { UpdateChecker.check(userInitiated: true) } else { UpdateChecker.restartIntoWaiting() }
            } label: {
                Text(updates.waiting.map { L("Restart to get \($0.version)") } ?? L("Check for updates")).underline(color: PL.track).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle()).foregroundStyle(updates.waiting == nil ? PL.muted : PL.accent)
            Toggle(L("Update automatically"), isOn: $store.settings.autoUpdate)
                .toggleStyle(.checkbox).controlSize(.small).foregroundStyle(PL.muted).padding(.top, 5)
                .help(L("New versions are downloaded while you read and installed when you quit PaperLens."))
                .onChange(of: store.settings.autoUpdate) { UpdateChecker.automaticChanged() }
        }
        .font(.system(size: 11.5))
    }
}

private struct AdvancedSettings: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Text(L("You rarely need these. Look here if translations keep failing or run slowly."))
            .font(.system(size: 12)).foregroundStyle(PL.muted).padding(.top, -2).padding(.bottom, 8)
        SettingRow(title: L("Calls at once per paper"), note: L("More is faster, but reaches your limit sooner")) {
            ChoiceMenu(value: "\(store.settings.concurrency)") {
                Picker(L("Calls at once per paper"), selection: $store.settings.concurrency) { ForEach(1...6, id: \.self) { Text("\($0)").tag($0) } }
                    .pickerStyle(.inline).labelsHidden()
            }
            .accessibilityLabel(L("Calls at once per paper"))
        }
        SettingRow(title: L("Request timeout"), note: L("Raise this if translations fail with a timeout")) {
            let now = store.settings.timeoutSeconds
            ChoiceMenu(value: Self.time(now)) {
                Picker(L("Request timeout"), selection: $store.settings.timeoutSeconds) {
                    ForEach(Set([60, 180, 300, 600, 900, now]).sorted(), id: \.self) { Text(Self.time($0)).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
            .accessibilityLabel(L("Request timeout"))
        }
        ToolRow(account: .claude, health: store.health["claude-cli"], path: $store.settings.claudePath)
        ToolRow(account: .gpt, health: store.health["codex-cli"], path: $store.settings.codexPath)
    }

    private static func time(_ seconds: Int) -> String { seconds % 60 == 0 ? L("\(seconds / 60) min") : L("\(seconds) sec") }
}

/// Where a command is, found by the app or set by hand.
private struct ToolRow: View {
    @EnvironmentObject var store: AppStore
    let account: CLIAccount
    let health: ProviderHealth?
    @Binding var path: String

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(account.command).font(.system(size: 13)).foregroundStyle(PL.text)
                HStack(spacing: 6) {
                    Circle().fill(health?.installed == true ? PL.good : PL.subtle).frame(width: 7, height: 7)
                    Text(line).lineLimit(1).truncationMode(.middle).help(line)
                }
                .font(.system(size: 11.5)).foregroundStyle(PL.muted)
            }
            Spacer(minLength: 0)
            if !path.isEmpty { Button(L("Find it for me")) { path = ""; store.checkHealth() }.buttonStyle(FieldStyle()) }
            Button(L("Choose...")) { choose() }.buttonStyle(FieldStyle())
        }
        .padding(.vertical, 9)
    }

    private var line: String {
        guard let health else { return L("Checking...") }
        guard health.installed, let found = health.executablePath else { return L("Not found") }
        let version = health.version.map { " · " + $0 } ?? ""
        return L("Found") + " · " + (found as NSString).abbreviatingWithTildeInPath + version
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.prompt = L("Choose")
        if let now = health?.executablePath { panel.directoryURL = URL(fileURLWithPath: now).deletingLastPathComponent() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        path = url.path
        store.checkHealth()
    }
}
