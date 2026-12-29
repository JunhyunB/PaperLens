import SwiftUI
import PaperLensCore

/// Who answers a question: the agent, one of the models its tool offers this account, and how hard it thinks.
/// The names all come from the tools (`ModelCatalog`). Kept per agent, so changing the agent brings its last choice back.
extension AppStore {
    func askModel(of agent: AskAgent) -> String {
        switch agent {
        case .claude: return settings.askClaudeModel
        case .codex: return settings.askCodexModel
        case .antigravity: return settings.askAntigravityModel
        }
    }

    func chooseToAsk(_ agent: AskAgent, model: String) {
        switch agent {
        case .claude: settings.askClaudeModel = model
        case .codex: settings.askCodexModel = model
        case .antigravity: settings.askAntigravityModel = model
        }
        askAgent = agent
    }

    /// The chosen effort, also when the chosen model does not have it. Antigravity: the level in the model's name.
    func askEffort(of agent: AskAgent) -> String {
        switch agent {
        case .claude: return settings.askClaudeEffort
        case .codex: return settings.askCodexEffort
        case .antigravity: return modelLists[.gemini]?.option(settings.askAntigravityModel)?.level ?? ""
        }
    }

    func chooseAskEffort(_ effort: String, of agent: AskAgent) {
        switch agent {
        case .claude: settings.askClaudeEffort = effort
        case .codex: settings.askCodexEffort = effort
        case .antigravity:
            if let m = modelLists[.gemini]?.siblings(of: settings.askAntigravityModel).first(where: { $0.level == effort }) { settings.askAntigravityModel = m.id }
        }
    }

    /// The effort that goes along with the question: nil = the model's own default.
    func askEffortToSend(_ agent: AskAgent) -> String? {
        let wanted = askEffort(of: agent)
        guard !wanted.isEmpty else { return nil }
        guard let list = modelLists[agent.account], agent != .antigravity else { return wanted }
        return list.effort(wanted, model: askModel(of: agent))
    }

    /// "Opus 5.6", "GPT-6.3-Astra", "Gemini Neon"; the agent's name while its default is not known.
    func askModelName(_ agent: AskAgent) -> String {
        let model = askModel(of: agent), list = modelLists[agent.account]
        if let o = list?.option(model) { return o.shortName }
        return model.isEmpty ? list?.defaultModel ?? agent.displayName : model
    }

    /// The models by name first; the names that move on with new releases after them.
    func askSections(_ agent: AskAgent) -> [ModelSection] {
        let list = modelLists[agent.account], chosen = askModel(of: agent)
        let all = agent == .antigravity ? ModelSection.all(of: list, chosen: chosen) { self.entry(of: $0) } : ModelSection.all(of: list, chosen: chosen)
        return [.standard, .fixed, .moving, .other].flatMap { kind in all.filter { $0.kind == kind } }
    }

    /// The level in use as bars: the chosen one, else the model's own.
    func askEffortMark(_ agent: AskAgent) -> EffortMark? {
        let list = modelLists[agent.account], model = askModel(of: agent)
        return EffortMark(askEffortToSend(agent) ?? list?.option(model)?.defaultEffort ?? list?.defaultEffort, of: list?.efforts(for: model) ?? [])
    }

    /// Which entry of a menu stands for a model with levels: the one at the level in use, else at medium.
    private func entry(of family: [ModelOption]) -> ModelOption? {
        let level = askEffort(of: .antigravity)
        return family.first { $0.level == level } ?? family.first { $0.level == "medium" } ?? family.first
    }
}

/// The button under the question: who answers, with which model, and how hard it thinks. Opens `AskPicker`.
struct AskChoiceButton: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var panel: PanelModel

    var body: some View {
        let agent = store.askAgent, mark = store.askEffortMark(agent)
        Button { panel.choosing.toggle() } label: {
            HStack(spacing: 7) {
                AgentLogo(agent: agent, size: 15)
                Text(store.askModelName(agent)).lineLimit(1)
                if let mark { EffortGlyph(mark: mark) }
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(PL.subtle)
            }
        }
        .buttonStyle(QuietChipStyle(on: panel.choosing))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { panel.chipFrame = $0 }
        .help("답할 모델과 effort: \(agent.displayName) \(store.askModelName(agent)), \(store.askEffortToSend(agent) ?? "기본")")
        .accessibilityLabel("답할 모델 \(store.askModelName(agent)), effort \(store.askEffortToSend(agent) ?? "기본")")
    }
}

private struct QuietChipStyle: ButtonStyle {
    let on: Bool
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, on: on) }

    private struct Face: View {
        let configuration: Configuration
        let on: Bool
        @State private var over = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(PL.text)
                .padding(.horizontal, 8).frame(height: 28)
                .background(shape.fill(on || over ? PL.hover : .clear))
                .contentShape(shape)
                .onHover { over = $0 }
        }
    }
}

struct AgentLogo: View {
    let agent: AskAgent
    let size: CGFloat

    var body: some View {
        if let image = Self.images[agent] {
            // OpenAI's mark comes in black and in white; the other two keep their colours.
            Image(nsImage: image).renderingMode(agent == .codex ? .template : .original).resizable().scaledToFit()
                .foregroundStyle(PL.text).frame(width: size, height: size).accessibilityHidden(true)
        }
    }

    private static let images: [AskAgent: NSImage] = Dictionary(uniqueKeysWithValues: AskAgent.allCases.compactMap { a in
        a.logo.flatMap(NSImage.init(contentsOf:)).map { (a, $0) }
    })
}

struct EffortGlyph: View {
    let mark: EffortMark

    var body: some View {
        switch mark {
        case .name(let name): Text(name).font(.system(size: 12)).foregroundStyle(PL.muted).lineLimit(1).fixedSize()
        case .bars(let count, let filled):
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<count, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1).fill(PL.text.opacity(i < filled ? 1 : 0.24))
                        .frame(width: 2.5, height: 5 + 7 * CGFloat(i) / CGFloat(max(1, count - 1)))
                }
            }
            .frame(height: 12)
        }
    }
}

/// Everything about who answers in one card: the tools at the left, their models, the levels at the right.
struct AskPicker: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var panel: PanelModel
    @ObservedObject var accounts: AccountsModel
    @State private var query = ""
    /// The row the arrow keys are at.
    @State private var at: String?
    @FocusState private var searching: Bool

    private struct Row: Identifiable {
        let agent: AskAgent, model: String, name: String
        var detail: String?
        var id: String { agent.rawValue + " " + model }
    }
    private struct Group: Identifiable { let id: Int, title: String?, rows: [Row] }

    var body: some View {
        let agent = store.askAgent, groups = self.groups
        HStack(spacing: 0) {
            rail(agent)
            Rectangle().fill(PL.line).frame(width: 1)
            VStack(spacing: 0) {
                search
                Rectangle().fill(PL.line).frame(height: 1)
                models(groups, agent)
            }
            Rectangle().fill(PL.line).frame(width: 1)
            efforts(agent).frame(width: 98)
        }
        .frame(height: 316)
        .background(PL.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PL.line))
        .shadow(color: .black.opacity(0.16), radius: 16, y: 8)
        .background(PickerEvents(chip: panel.chipFrame) { act($0) })
        .onAppear { searching = true; store.refreshModels() }
        .onChange(of: query) { _, _ in at = query.isEmpty ? nil : self.groups.first?.rows.first?.id }
    }

    // MARK: Columns

    private func rail(_ agent: AskAgent) -> some View {
        VStack(spacing: 4) {
            ForEach(AskAgent.allCases) { a in
                Button { query = ""; store.chooseToAsk(a, model: store.askModel(of: a)) } label: {
                    AgentLogo(agent: a, size: 19).frame(width: 34, height: 34)
                        .background { if a == agent { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(PL.card).shadow(color: .black.opacity(0.12), radius: 1, y: 0.5) } }
                        .opacity(accounts.status[a.account]?.installed == false ? 0.35 : 1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help(a.displayName).accessibilityLabel(a.displayName).accessibilityAddTraits(a == agent ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(5)
        .background(PL.chrome)
    }

    private var search: some View {
        HStack(spacing: 6) {
            TextField("", text: $query, prompt: Text("모델 찾기").foregroundStyle(PL.subtle))
                .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(PL.text).focused($searching)
            if store.readingModels.isEmpty {
                Button { store.refreshModels(force: true) } label: { Image(systemName: "arrow.clockwise").font(.system(size: 10.5, weight: .medium)).foregroundStyle(PL.subtle) }
                    .buttonStyle(PressStyle()).help("모델 목록 새로 받기").accessibilityLabel("모델 목록 새로 받기")
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .padding(.leading, 12).padding(.trailing, 10).frame(height: 36)
    }

    private func models(_ groups: [Group], _ agent: AskAgent) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { group in
                        if let title = group.title { heading(title) }
                        ForEach(group.rows) { row in
                            PickerRow(on: row.agent == agent && row.model == store.askModel(of: agent), pointed: row.id == at, name: row.name, detail: row.detail,
                                      logo: query.isEmpty ? nil : row.agent) { choose(row) }
                                .id(row.id)
                        }
                    }
                    if query.isEmpty, let problem = store.modelProblems[agent.account] {
                        Text(store.modelLists[agent.account] == nil ? problem : "목록을 새로 받지 못했습니다. \(problem)")
                            .font(.system(size: 11.5)).foregroundStyle(PL.warn).padding(10).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 5).padding(.horizontal, 4)
            }
            .scrollIndicators(.never)
            .onAppear { proxy.scrollTo(agent.rawValue + " " + store.askModel(of: agent), anchor: .center) }
            .onChange(of: at) { _, id in if let id { proxy.scrollTo(id) } }
            .onChange(of: agent) { _, a in proxy.scrollTo(a.rawValue + " " + store.askModel(of: a), anchor: .center) }
        }
    }

    private func efforts(_ agent: AskAgent) -> some View {
        let list = store.modelLists[agent.account], option = list?.option(store.askModel(of: agent))
        let levels = list?.efforts(for: store.askModel(of: agent)) ?? []
        // Nothing but the default is checked when the model does not have the chosen level.
        let sent: String? = store.askEffort(of: agent).isEmpty ? nil : store.askEffortToSend(agent)
        return VStack(alignment: .leading, spacing: 0) {
            Text("effort").font(.system(size: 12.5)).foregroundStyle(PL.subtle).padding(.leading, 12).frame(height: 36)
            Rectangle().fill(PL.line).frame(height: 1)
            VStack(spacing: 0) {
                if levels.isEmpty {
                    Text("이 모델에는 없습니다").font(.system(size: 11.5)).foregroundStyle(PL.subtle).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    if agent != .antigravity {
                        PickerRow(on: sent == nil, name: "기본", hint: option?.defaultEffort.map { "모델 기본값 (\($0))" } ?? "모델 기본값") { store.chooseAskEffort("", of: agent) }
                    }
                    ForEach(levels, id: \.self) { e in PickerRow(on: e == sent, name: e) { store.chooseAskEffort(e, of: agent) } }
                }
            }
            .padding(.vertical, 5).padding(.horizontal, 4)
            Spacer(minLength: 0)
        }
        .help("답하기 전에 얼마나 오래 생각할지. 아래로 갈수록 오래 생각합니다.")
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(PL.subtle).padding(.leading, 8).padding(.top, 9).padding(.bottom, 3)
    }

    // MARK: Rows

    /// The models of the tool in use, or everything that matches the search.
    private var groups: [Group] {
        let agent = store.askAgent, words = Self.key(query)
        func rows(_ a: AskAgent, _ s: ModelSection) -> [Row] { s.items.map { Row(agent: a, model: $0.id, name: $0.id.isEmpty ? "기본값" : $0.name, detail: $0.detail) } }
        if words.isEmpty { return store.askSections(agent).map { Group(id: $0.id, title: $0.kind == .fixed ? nil : $0.title, rows: rows(agent, $0)) } }
        let found = AskAgent.allCases.enumerated().map { i, a in
            Group(id: i, title: nil, rows: store.askSections(a).flatMap { rows(a, $0) }.filter { !$0.model.isEmpty && Self.key($0.name + $0.model + ($0.detail ?? "")).contains(words) })
        }.filter { !$0.rows.isEmpty }
        guard found.isEmpty else { return found }
        let typed = query.trimmingCharacters(in: .whitespaces)
        return [Group(id: 0, title: "목록에 없는 이름", rows: [Row(agent: agent, model: typed, name: typed, detail: "그대로 요청")])]
    }

    private static func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "." } }

    private func choose(_ row: Row) {
        store.chooseToAsk(row.agent, model: row.model)
        query = ""
    }

    private func act(_ event: PickerEvents.Event) {
        let rows = groups.flatMap(\.rows)
        switch event {
        case .close: panel.choosing = false
        case .leave: panel.choosing = false; panel.focusInputToken += 1
        case .move(let step):
            let start = at ?? store.askAgent.rawValue + " " + store.askModel(of: store.askAgent)
            let i = rows.firstIndex { $0.id == start }.map { $0 + step } ?? 0
            if rows.indices.contains(i) { at = rows[i].id }
        case .take:
            if let row = rows.first(where: { $0.id == at }) { choose(row) }
            panel.choosing = false
            panel.focusInputToken += 1
        }
    }
}

private struct PickerRow: View {
    let on: Bool
    var pointed = false
    let name: String
    var detail: String?
    var logo: AskAgent?
    var hint: String?
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let logo { AgentLogo(agent: logo, size: 13) }
                Text(name).font(.system(size: 13)).foregroundStyle(PL.text).lineLimit(1).layoutPriority(1)
                if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(PL.subtle).lineLimit(1) }
                Spacer(minLength: 0)
                if on { Image(systemName: "checkmark").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(PL.text) }
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(over || pointed ? PL.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(hint ?? detail.map { "\(name) (\($0))" } ?? name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Closes the card on a click elsewhere or esc, and gives it the arrow keys while the search field has the keyboard.
struct PickerEvents: NSViewRepresentable {
    /// `leave`: esc.
    enum Event { case close, leave, take, move(Int) }
    /// The button that opened the card (top left origin): its own click closes the card.
    let chip: CGRect
    let act: (Event) -> Void

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.chip = chip; view.act = act }

    final class Catcher: NSView {
        var chip = CGRect.zero
        var act: (Event) -> Void = { _ in }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] e in
                MainActor.assumeIsolated { self?.take(e) == true } ? nil : e
            }
        }

        /// True: nobody else gets the event.
        private func take(_ e: NSEvent) -> Bool {
            guard let window, e.window === window else { return false }
            if e.type != .keyDown {
                let p = e.locationInWindow, top = (window.contentView?.frame.height ?? 0) - p.y
                if !bounds.contains(convert(p, from: nil)), !chip.contains(CGPoint(x: p.x, y: top)) { act(.close) }
                return false
            }
            // Korean being put together takes these keys first.
            if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
            switch e.keyCode {
            case 53: act(.leave)
            case 36, 76: act(.take)
            case 125: act(.move(1))
            case 126: act(.move(-1))
            default: return false
            }
            return true
        }
    }
}
