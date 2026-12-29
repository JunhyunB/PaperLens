import SwiftUI
import PaperLensCore

/// Keeping the model menus in step with the installed tools: asked at launch, when the settings open, after a
/// sign-in, and when the person comes back to the app after a tool was updated (or half an hour later).
extension AppStore {
    func refreshModels(_ accounts: [CLIAccount] = CLIAccount.allCases, force: Bool = false) {
        for a in accounts where !readingModels.contains(a) {
            let path = settings.cliPath(a)
            let tool = ModelCatalog.toolStamp(a, override: path)
            if !force, let last = modelsAsked[a], last.tool == tool, Date().timeIntervalSince(last.at) < 1800 { continue }
            modelsAsked[a] = (Date(), tool)
            readingModels.insert(a)
            Task {
                do {
                    modelLists[a] = try await ModelCatalog.read(a, override: path)
                    modelProblems[a] = nil
                    AppSettings.saveModelLists(modelLists)
                } catch {
                    modelProblems[a] = error.localizedDescription
                }
                readingModels.remove(a)
            }
        }
    }
}

extension AppSettings {
    private static let modelsKey = "paperlens.models"

    /// The last answers, so the menus are filled before the tools answer (or without them).
    static func savedModelLists() -> [CLIAccount: ModelList] {
        guard let data = defaults.data(forKey: modelsKey),
              let saved = try? JSONDecoder().decode([String: ModelList].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in CLIAccount(rawValue: k).map { ($0, v) } })
    }

    static func saveModelLists(_ lists: [CLIAccount: ModelList]) {
        let byName = Dictionary(uniqueKeysWithValues: lists.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(byName) { defaults.set(data, forKey: modelsKey) }
    }
}

/// The entries of a model menu: what the tool offers now, and the chosen model even when the tool does not list it.
struct ModelSection: Identifiable {
    struct Item: Identifiable {
        let id: String, name: String
        /// What "CLI 기본값" or a moving name means right now.
        var detail: String? = nil
        var label: String { detail.map { id.isEmpty ? "\(name) (\($0))" : "\(name) · 지금 \($0)" } ?? name }
    }
    enum Kind { case standard, moving, fixed, other }
    let id: Int
    let kind: Kind
    var title: String?
    let items: [Item]

    /// - allowsDefault: whether "no model named" is offered. otherProviders: Codex can also list models of other providers.
    /// - entry: puts the levels of one model (Antigravity) into one entry, and says which level that entry picks.
    static func all(of list: ModelList?, chosen: String, allowsDefault: Bool = true, otherProviders: Bool = false,
                    entry: (([ModelOption]) -> ModelOption?)? = nil) -> [ModelSection] {
        let models = (list?.models ?? []).filter { $0.group == nil || otherProviders || $0.id == chosen }
        let moving = models.filter { $0.current != nil }
        let fixed = models.filter { $0.current == nil && $0.group == nil }
        var out: [ModelSection] = []
        func add(_ kind: Kind, _ title: String?, _ items: [Item]) { if !items.isEmpty { out.append(ModelSection(id: out.count, kind: kind, title: title, items: items)) } }
        if allowsDefault || chosen.isEmpty {
            add(.standard, nil, [Item(id: "", name: "CLI 기본값", detail: allowsDefault ? list?.defaultModel : nil)])
        }
        add(.moving, "항상 최신", moving.map { Item(id: $0.id, name: $0.id, detail: $0.current) })
        var seen = Set<String>()
        add(.fixed, moving.isEmpty ? nil : "버전 고정", fixed.compactMap { m in
            guard let entry, let family = m.family else { return Item(id: m.id, name: m.displayName) }
            guard seen.insert(family).inserted, let pick = entry(fixed.filter { $0.family == family }) else { return nil }
            return Item(id: pick.id, name: family)
        })
        for group in Set(models.compactMap(\.group)).sorted() { add(.other, group, models.filter { $0.group == group }.map { Item(id: $0.id, name: $0.id) }) }
        if !chosen.isEmpty, !models.contains(where: { $0.id == chosen }) { add(.other, "직접 입력", [Item(id: chosen, name: chosen)]) }
        return out
    }
}

struct ModelChoices: View {
    let list: ModelList?
    let chosen: String
    var allowsDefault = true
    var otherProviders = false

    var body: some View {
        ForEach(ModelSection.all(of: list, chosen: chosen, allowsDefault: allowsDefault, otherProviders: otherProviders)) { section in
            if let title = section.title {
                Section(title) { ForEach(section.items) { Text($0.label).tag($0.id) } }
            } else {
                if section.id > 0 { Divider() }
                ForEach(section.items) { Text($0.label).tag($0.id) }
            }
        }
    }
}

/// The effort levels of the chosen model.
struct EffortChoices: View {
    let list: ModelList?
    let model: String
    let chosen: String

    var body: some View {
        let efforts = list?.efforts(for: model) ?? []
        Text("CLI 기본값" + (list?.defaultEffort.map { " (\($0))" } ?? "")).tag("")
        ForEach(efforts, id: \.self) { Text($0).tag($0) }
        if !chosen.isEmpty, !efforts.contains(chosen) {
            Text(list?.option(model) == nil ? chosen : "\(chosen) (이 모델에는 없음)").tag(chosen)
        }
    }
}

/// A row in the settings: a model from the tool's own list, or any name typed by hand.
struct ModelPicker: View {
    @EnvironmentObject var store: AppStore
    let title: String
    let account: CLIAccount
    @Binding var model: String
    var allowsDefault = true
    var otherProviders = false
    /// Adds where the list comes from and the button to read it again.
    var showsSource = false
    @State private var typing = false

    private static let typed = "__typed__"

    var body: some View {
        let list = store.modelLists[account]
        HStack {
            Picker(title, selection: Binding(get: { typing ? Self.typed : model },
                                             set: { typing = $0 == Self.typed; if !typing { model = $0 } })) {
                ModelChoices(list: list, chosen: model, allowsDefault: allowsDefault, otherProviders: otherProviders)
                Divider()
                Text("직접 입력...").tag(Self.typed)
            }
            if showsSource {
                if store.readingModels.contains(account) {
                    ProgressView().controlSize(.small)
                } else {
                    Button { store.refreshModels([account], force: true) } label: { Image(systemName: "arrow.clockwise") }
                        .help("\(account.toolName)에 모델 목록을 다시 물어봅니다")
                }
            }
        }
        if typing { TextField("모델 이름", text: $model) }
        if let problem = store.modelProblems[account], showsSource || store.accounts.status[account]?.installed != false {
            caption("모델 목록을 새로 받지 못했습니다: \(problem)" + (list == nil ? "" : " 지난번 목록을 보여 줍니다."), warns: true)
        } else if let list, !model.isEmpty, !typing, list.option(model) == nil {
            caption("\(model): 설치된 \(tool(list))의 목록에 없는 이름입니다. 그대로 요청합니다. 새로 나온 모델이면 CLI를 업데이트했을 때 목록에 나옵니다.")
        } else if showsSource, let list {
            caption("목록 출처: \(tool(list)) (\(list.readAt.formatted(date: .numeric, time: .shortened)) 확인)")
        }
    }

    private func tool(_ list: ModelList) -> String { account.toolName + (list.toolVersion.map { " \($0)" } ?? "") }

    private func caption(_ text: String, warns: Bool = false) -> some View {
        Text(text).font(.caption).foregroundStyle(warns ? AnyShapeStyle(PL.warn) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
    }
}
