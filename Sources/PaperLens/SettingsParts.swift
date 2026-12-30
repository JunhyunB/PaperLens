import SwiftUI
import AppKit
import PaperLensCore

/// The controls of the settings and of the first-run screen.

/// A name at the left, its control at the right, and a line of explanation under the name.
struct SettingRow<Control: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13)).foregroundStyle(PL.text)
                if let note { Text(note).font(.system(size: 11.5)).foregroundStyle(PL.muted) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            control
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .contain)
    }
}

struct SettingToggle: View {
    let title: String
    @Binding var on: Bool

    var body: some View {
        SettingRow(title: title) {
            Toggle(title, isOn: $on).toggleStyle(.switch).controlSize(.small).labelsHidden().tint(PL.accent)
        }
        .contentShape(Rectangle())
        .onTapGesture { on.toggle() }
    }
}

/// A menu that shows what is chosen, with the two small arrows.
struct ChoiceMenu<Items: View>: View {
    let value: String
    var width: CGFloat = 230
    @ViewBuilder let items: Items

    var body: some View {
        Menu { items } label: {
            HStack(spacing: 8) {
                Text(value).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(PL.muted)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FieldStyle())
        .frame(maxWidth: width, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityValue(value)
    }
}

/// White, with a hairline: menus and small buttons in the settings.
struct FieldStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var over = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .font(.system(size: 13)).foregroundStyle(PL.text).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 28)
                .background(shape.fill(PL.card))
                .overlay(shape.fill((over && enabled) || configuration.isPressed ? PL.hover : .clear))
                .overlay(shape.strokeBorder(PL.line))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(shape)
                .onHover { over = $0 }
        }
    }
}

struct Segments: View {
    let items: [(value: String, title: String)]
    let selection: String
    let select: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 1) {
            ForEach(items, id: \.value) { item in
                let on = item.value == selection
                Button { select(item.value) } label: {
                    Text(item.title).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(on ? PL.text : PL.text2)
                        .padding(.horizontal, 11).frame(height: 25)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(scheme == .dark ? Color(white: 0.29) : .white)
                                    .shadow(color: .black.opacity(0.16), radius: 1, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(PL.pill))
        .fixedSize()
    }
}

/// One of a few choices that need more than a word.
struct PickCard<Content: View>: View {
    let on: Bool
    let label: String
    let choose: () -> Void
    @ViewBuilder let content: Content
    @State private var over = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        content
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(PL.card))
            .overlay(shape.strokeBorder(on ? PL.accent : over ? PL.subtle : PL.line, lineWidth: on ? 2 : 1))
            .contentShape(shape)
            .onTapGesture(perform: choose)
            .onHover { over = $0 }
            .environment(\.overCard, over)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { choose() }
    }
}

extension EnvironmentValues {
    /// Whether the mouse is over the card a view is in.
    @Entry var overCard = false
}

/// Cards of the same height side by side.
struct CardRow<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { HStack(alignment: .top, spacing: 8) { content }.fixedSize(horizontal: false, vertical: true) }
}

// MARK: - Who translates, who answers

/// The tools to choose from, each with the state of its sign-in.
struct AgentCards: View {
    @EnvironmentObject var store: AppStore
    let agents: [AskAgent]
    let selection: AskAgent
    let choose: (AskAgent) -> Void

    var body: some View {
        CardRow {
            ForEach(agents) { a in
                PickCard(on: a == selection, label: a.displayName, choose: { choose(a) }) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 7) {
                            AgentLogo(agent: a, size: 15)
                            Text(a.displayName).font(.system(size: 13, weight: .semibold)).foregroundStyle(PL.text)
                        }
                        SignInLine(accounts: store.accounts, account: a.account)
                    }
                }
            }
        }
    }
}

/// The model and how hard it thinks, for translation or for answers.
struct ModelRow: View {
    @EnvironmentObject var store: AppStore
    let agent: AskAgent
    let sections: [ModelSection]
    @Binding var model: String
    /// The level in use, its name in the menu, and the ones to choose from.
    let effort: String
    let efforts: [(value: String, title: String)]
    let chooseEffort: (String) -> Void
    @State private var typing = false
    @FocusState private var writing: Bool

    var body: some View {
        let account = agent.account, list = store.modelLists[account]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Text(L("Model")).foregroundStyle(PL.text2)
                ChoiceMenu(value: name(list), width: 250) { modelItems(account, list) }.accessibilityLabel(L("Model"))
                if store.readingModels.contains(account) { ProgressView().controlSize(.mini) }
                if !efforts.isEmpty {
                    Text("Effort").foregroundStyle(PL.text2).padding(.leading, 9)
                    ChoiceMenu(value: efforts.first { $0.value == effort }?.title ?? effort, width: 170) {
                        Picker("Effort", selection: Binding(get: { effort }, set: { chooseEffort($0) })) {
                            ForEach(efforts, id: \.value) { Text($0.title).tag($0.value) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                    .accessibilityLabel("Effort")
                }
                Spacer(minLength: 0)
            }
            if typing {
                HStack(spacing: 8) {
                    TextField("", text: $model, prompt: Text(L("Model name")).foregroundStyle(PL.subtle))
                        .textFieldStyle(.plain).padding(.horizontal, 10).frame(width: 260, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PL.line))
                        .focused($writing)
                        .onSubmit { typing = false }
                    Button(L("Done")) { typing = false }.buttonStyle(FieldStyle())
                }
            }
            if let problem = store.modelProblems[account], store.accounts.status[account]?.installed != false {
                note(L("Couldn't refresh the model list: \(problem)") + (list == nil ? "" : L(" Showing the last one.")), warns: true)
            } else if let list, !model.isEmpty, !typing, list.option(model) == nil {
                note(L("\(model) is not in the list of the installed \(account.toolName). It is requested as typed. If it is a new model, it will show up once the CLI is updated."))
            }
        }
        .font(.system(size: 13))
        .padding(.top, 10).padding(.bottom, 4)
        .onChange(of: agent) { typing = false }
    }

    private func name(_ list: ModelList?) -> String {
        for s in sections { if let item = s.items.first(where: { $0.id == model }) { return item.label } }
        // One of the levels of a model that stands in the menu once (Antigravity).
        return list?.option(model)?.shortName ?? (model.isEmpty ? L("\(agent.displayName) default") : model)
    }

    @ViewBuilder
    private func modelItems(_ account: CLIAccount, _ list: ModelList?) -> some View {
        Picker(L("Model"), selection: Binding(get: { model }, set: { typing = false; model = $0 })) {
            ForEach(sections) { section in
                if let title = section.title {
                    Section(title) { ForEach(section.items) { Text($0.label).tag($0.id) } }
                } else {
                    ForEach(section.items) { Text($0.label).tag($0.id) }
                }
            }
        }
        .pickerStyle(.inline).labelsHidden()
        let others = Dictionary(grouping: (list?.models ?? []).filter { $0.group != nil }) { $0.group ?? "" }
        if !others.isEmpty {
            Menu(L("Other providers")) {
                ForEach(others.keys.sorted(), id: \.self) { group in
                    Section(group) { ForEach(others[group] ?? []) { m in Button(m.id) { typing = false; model = m.id } } }
                }
            }
        }
        Divider()
        Button(L("Type a name...")) { typing = true; writing = true }
        Button(L("Refresh the model list")) { store.refreshModels([account], force: true) }
        if let list {
            Section(L("List from \(account.toolName + (list.toolVersion.map { " \($0)" } ?? "")) (checked \(list.readAt.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: UILanguage.current.locale))))")) {}
        }
    }

    private func note(_ text: String, warns: Bool = false) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(warns ? PL.warn : PL.muted).fixedSize(horizontal: false, vertical: true)
    }
}

/// What the translations are made with.
struct TranslatorSetting: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let agent: AskAgent = store.engineAccount == .gpt ? .codex : .claude
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Translate with")).font(.system(size: 13)).foregroundStyle(PL.text).padding(.top, 9).padding(.bottom, 8)
            AgentCards(agents: [.claude, .codex], selection: agent) { store.settings.providerID = $0 == .codex ? "codex-cli" : "claude-cli" }
            if agent == .claude {
                let list = store.modelLists[.claude], model = store.settings.claudeModel
                let levels = list?.efforts(for: model) ?? []
                ModelRow(agent: .claude, sections: ModelSection.byName(list, chosen: model, tool: "Claude", allowsDefault: false), model: $store.settings.claudeModel,
                         effort: store.settings.claudeEffort,
                         efforts: [(ClaudeCLIProvider.noEffort, L("Default"))] + EffortNames.all(levels, chosen: store.settings.claudeEffort, except: ClaudeCLIProvider.noEffort)) {
                    store.settings.claudeEffort = $0
                }
            } else {
                let list = store.modelLists[.gpt], model = store.settings.codexModel
                ModelRow(agent: .codex, sections: ModelSection.byName(list, chosen: model, tool: "Codex"), model: $store.settings.codexModel,
                         effort: store.settings.codexEffort, efforts: EffortNames.withDefault(list, model: model, chosen: store.settings.codexEffort, tool: "Codex")) {
                    store.settings.codexEffort = $0
                }
            }
        }
    }
}

enum EffortNames {
    /// The levels, and the chosen one even when this model does not have it.
    static func all(_ levels: [String], chosen: String, except: String = "") -> [(value: String, title: String)] {
        levels.map { ($0, $0) } + (chosen == except || levels.contains(chosen) ? [] : [(chosen, levels.isEmpty ? chosen : L("\(chosen) (not for this model)"))])
    }

    static func withDefault(_ list: ModelList?, model: String, chosen: String, tool: String) -> [(value: String, title: String)] {
        let levels = list?.efforts(for: model) ?? []
        if levels.isEmpty, chosen.isEmpty { return [] }
        let own = list?.option(model)?.defaultEffort ?? list?.defaultEffort
        return [("", own.map { L("\($0) (\(tool) default)") } ?? L("\(tool) default"))] + all(levels, chosen: chosen)
    }
}

// MARK: - Files

/// Where the paper files go, with what that choice needs to know.
struct FilesSetting: View {
    @EnvironmentObject var store: AppStore
    @State private var naming = false

    var body: some View {
        let keep = store.settings.keepFiles
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Keep paper files in")).font(.system(size: 13)).foregroundStyle(PL.text).padding(.top, 9).padding(.bottom, 8)
            CardRow {
                card("folder", L("Folder"), L("Plain files, sorted by title"))
                card("obsidian", "Obsidian", L("Notes in your vault"))
                card("app", L("Only in PaperLens"), L("No separate files"))
            }
            .padding(.bottom, 4)
            if keep == "folder" {
                SettingRow(title: L("Location")) {
                    PathText(path: store.settings.filesFolder)
                    Button(L("Choose...")) { if let p = Self.chooseFolder(at: store.settings.filesFolder) { store.settings.filesFolder = p } }.buttonStyle(FieldStyle())
                }
            } else if keep == "obsidian" {
                SettingRow(title: "Vault") {
                    PathText(path: store.settings.vaultPath)
                    VaultMenu()
                }
                SettingRow(title: L("Folder names and note template"), note: [store.settings.inboxFolder, store.settings.translationsFolder, store.settings.papersFolder].filter { !$0.isEmpty }.joined(separator: ", ")) {
                    Button(L("Edit...")) { naming.toggle() }.buttonStyle(FieldStyle())
                        .popover(isPresented: $naming, arrowEdge: .bottom) { VaultNames().environmentObject(store) }
                }
            }
            if keep != "app" { SettingToggle(title: L("Save as soon as a translation finishes"), on: $store.settings.autoExport) }
        }
    }

    private func card(_ value: String, _ title: String, _ text: String) -> some View {
        PickCard(on: store.settings.keepFiles == value, label: title, choose: { store.settings.keepFiles = value }) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(PL.text)
                Text(text).font(.system(size: 11.5)).foregroundStyle(PL.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The path the way it is kept: with "~" for the home folder.
    static func chooseFolder(at path: String = "") -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Choose")
        if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }
}

struct PathText: View {
    let path: String

    var body: some View {
        let short = (path as NSString).abbreviatingWithTildeInPath
        Text(path.isEmpty ? L("None chosen") : short)
            .font(.system(size: 12)).foregroundStyle(path.isEmpty ? PL.warn : PL.text2)
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: 270, alignment: .trailing)
            .help(short)
    }
}

/// The vaults Obsidian knows about, or any other folder.
private struct VaultMenu: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let known = AppSettings.knownObsidianVaults()
        if known.isEmpty {
            Button(L("Choose...")) { choose() }.buttonStyle(FieldStyle())
        } else {
            Menu(L("Choose...")) {
                Section(L("Vaults in Obsidian")) {
                    ForEach(known, id: \.self) { path in
                        Button("\((path as NSString).lastPathComponent)  (\((path as NSString).abbreviatingWithTildeInPath))") { store.settings.vaultPath = path }
                    }
                }
                Button(L("Another folder...")) { choose() }
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(FieldStyle()).fixedSize()
        }
    }

    private func choose() {
        if let p = FilesSetting.chooseFolder(at: store.settings.vaultPath) { store.settings.vaultPath = (p as NSString).expandingTildeInPath }
    }
}

/// Names of the folders in the vault, and the template of a new paper note.
private struct VaultNames: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            field(L("New paper notes"), $store.settings.inboxFolder, "10_INBOX")
            field(L("Translations"), $store.settings.translationsFolder, "11_Translations")
            field(L("Notes of papers you have read"), $store.settings.papersFolder, "15_Papers")
            HStack(alignment: .bottom, spacing: 8) {
                field(L("Note template"), $store.settings.templatePath, L("Built-in template"))
                Button(L("Choose...")) { chooseTemplate() }.buttonStyle(FieldStyle())
            }
            Text(L("Folders that do not exist are created on the first save."))
                .font(.system(size: 11.5)).foregroundStyle(PL.muted)
        }
        .padding(16)
        .frame(width: 380)
    }

    private func field(_ title: String, _ text: Binding<String>, _ empty: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(PL.muted)
            TextField(title, text: text, prompt: Text(empty).foregroundStyle(PL.subtle)).textFieldStyle(.roundedBorder).labelsHidden()
        }
    }

    private func chooseTemplate() {
        let root = (store.settings.vaultPath as NSString).expandingTildeInPath
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        panel.directoryURL = URL(fileURLWithPath: root)
        panel.prompt = L("Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.settings.templatePath = url.path.hasPrefix(root + "/") ? String(url.path.dropFirst(root.count + 1)) : url.path
    }
}
