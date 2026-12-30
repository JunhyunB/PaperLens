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
        /// What the default or a moving name means right now.
        var detail: String? = nil
        var label: String { detail.map { id.isEmpty ? "\($0) (\(name))" : L("\(name) · now \($0)") } ?? name }
    }
    enum Kind { case standard, moving, fixed, other }
    let id: Int
    let kind: Kind
    var title: String?
    let items: [Item]

    /// The models by name first; the names that move on with new releases after them.
    static func byName(_ list: ModelList?, chosen: String, tool: String, allowsDefault: Bool = true, entry: (([ModelOption]) -> ModelOption?)? = nil) -> [ModelSection] {
        let all = all(of: list, chosen: chosen, tool: tool, allowsDefault: allowsDefault, entry: entry)
        return [.standard, .fixed, .moving, .other].flatMap { kind in all.filter { $0.kind == kind } }
    }

    /// - tool: whose default it is ("Codex"). allowsDefault: whether "no model named" is offered.
    /// - entry: puts the levels of one model (Antigravity) into one entry, and says which level that entry picks.
    private static func all(of list: ModelList?, chosen: String, tool: String, allowsDefault: Bool,
                            entry: (([ModelOption]) -> ModelOption?)?) -> [ModelSection] {
        let models = (list?.models ?? []).filter { $0.group == nil || $0.id == chosen }
        let moving = models.filter { $0.current != nil }
        let fixed = models.filter { $0.current == nil && $0.group == nil }
        var out: [ModelSection] = []
        func add(_ kind: Kind, _ title: String?, _ items: [Item]) { if !items.isEmpty { out.append(ModelSection(id: out.count, kind: kind, title: title, items: items)) } }
        if allowsDefault || chosen.isEmpty {
            add(.standard, nil, [Item(id: "", name: L("\(tool) default"), detail: allowsDefault ? list?.defaultModel : nil)])
        }
        add(.moving, L("Always the latest"), moving.map { Item(id: $0.id, name: $0.id, detail: $0.current) })
        var seen = Set<String>()
        add(.fixed, moving.isEmpty ? nil : L("Fixed version"), fixed.compactMap { m in
            guard let entry, let family = m.family else { return Item(id: m.id, name: m.displayName) }
            guard seen.insert(family).inserted, let pick = entry(fixed.filter { $0.family == family }) else { return nil }
            return Item(id: pick.id, name: family)
        })
        for group in Set(models.compactMap(\.group)).sorted() { add(.other, group, models.filter { $0.group == group }.map { Item(id: $0.id, name: $0.id) }) }
        if !chosen.isEmpty, !models.contains(where: { $0.id == chosen }) { add(.other, L("Typed by hand"), [Item(id: chosen, name: chosen)]) }
        return out
    }
}
