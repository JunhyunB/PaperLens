import SwiftUI
import PaperLensCore

/// Right panel: the memos of the selected paper, and questions to an agent.
struct NotesPanel: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var panel: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PillTabs(items: [.init(value: PanelModel.Tab.memo, title: title("메모", panel.notes.memos.count)),
                             .init(value: PanelModel.Tab.ask, title: title("질문", panel.notes.conversations.count))],
                     selection: panel.tab, raised: true) { panel.tab = $0 }
                .padding(.leading, 18)
                .padding(.top, 4)
                .padding(.bottom, 10)
            if panel.paperID == nil {
                placeholder("논문을 고르면 메모와 질문이 여기에 나옵니다")
            } else if panel.tab == .memo {
                MemoList(panel: panel)
            } else {
                AskView(panel: panel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func title(_ name: String, _ count: Int) -> String { count == 0 ? name : "\(name) \(count)" }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(PL.muted).multilineTextAlignment(.center)
            .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The selected sentence a memo or a question belongs to; a click shows it in the text.
struct QuoteView: View {
    @EnvironmentObject var store: AppStore
    let anchor: NoteAnchor
    let color: Color
    var open: (() -> Void)? = nil
    @State private var over = false

    var body: some View {
        Button { open?() ?? store.jump(to: anchor) } label: {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(anchor.quote.isEmpty ? anchor.source : anchor.quote)
                        .font(.system(size: 12.5)).lineSpacing(3)
                        .foregroundStyle(over ? PL.text2 : PL.muted).lineLimit(3)
                        .multilineTextAlignment(.leading)
                    if anchor.missing == true {
                        Text("페이지가 바뀌어 이 문장을 찾지 못했습니다").font(.system(size: 11.5)).foregroundStyle(PL.warn)
                    }
                }
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help("본문에서 이 문장 보기")
    }
}

struct MemoList: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var panel: PanelModel

    var body: some View {
        let memos = panel.notes.memosInOrder(of: panel.paperID.flatMap { store.document(for: $0)?.paper })
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if memos.isEmpty {
                            Text("본문에서 문장을 끌어 고른 뒤 \"메모\"를 누르면 여기에 적을 수 있습니다.")
                                .font(.system(size: 12.5)).lineSpacing(3).foregroundStyle(PL.muted).padding(.top, 10)
                        }
                        ForEach(memos) { memo in
                            MemoCard(memo: memo, focused: panel.focusMemoID == memo.id, active: panel.activeMemoID == memo.id)
                                .id(memo.id)
                        }
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
                .onChange(of: panel.flashMemoID) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
                .onChange(of: panel.focusMemoID) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
            }
            Button { store.addMemo(anchor: nil) } label: {
                Label("논문 전체 메모", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(PlainCardStyle(height: 34))
            .help("문장에 붙이지 않는 메모")
            .padding(.leading, 18)
            .padding(.trailing, 16)
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
    }
}

struct MemoCard: View {
    @EnvironmentObject var store: AppStore
    let memo: Memo
    let focused: Bool
    /// The memo last opened: its sentence is the one marked in the text.
    let active: Bool
    @State private var text = ""
    @State private var over = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let anchor = memo.anchor { QuoteView(anchor: anchor, color: memo.agent == nil ? PL.memo : PL.accent) { store.openMemo(memo) } }
            if let question = memo.question {
                Text(question).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(PL.text).fixedSize(horizontal: false, vertical: true)
            }
            TextField("", text: $text, prompt: Text("메모").foregroundStyle(PL.subtle), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineSpacing(4)
                .foregroundStyle(PL.text)
                .lineLimit(1...40)
                .focused($editing)
                .onChange(of: editing) { _, now in
                    if now { store.openMemo(memo) } else { store.updateMemo(memo.id, text: text) }
                }
            HStack(spacing: 7) {
                if let agent = memo.agent.flatMap(AskAgent.init(rawValue:)) {
                    Text(agent.displayName + "의 답").font(.system(size: 11)).foregroundStyle(PL.text2)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(PL.pill, in: Capsule())
                }
                Text(memo.updatedAt.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11.5)).foregroundStyle(PL.subtle)
                Spacer()
                Button { store.deleteMemo(memo.id) } label: { Label("메모 삭제", systemImage: "trash") }
                    .buttonStyle(IconStyle(size: 24)).foregroundStyle(PL.subtle).help("메모 삭제")
                    .opacity(over || active || editing ? 1 : 0.45)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 11)
        .padding(.top, 13)
        .padding(.bottom, 9)
        .card(ring: active ? PL.memo : nil)
        .onTapGesture { store.openMemo(memo) }
        .onHover { over = $0 }
        .animation(.easeOut(duration: 0.15), value: active)
        .onAppear {
            text = memo.text
            if focused { editing = true; store.panel.focusMemoID = nil }
        }
        .onChange(of: memo.text) { _, new in if !editing { text = new } }
        .onChange(of: focused) { _, now in if now { editing = true; store.panel.focusMemoID = nil } }
        .onDisappear { store.updateMemo(memo.id, text: text) }
    }
}

struct AskView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var panel: PanelModel
    @FocusState private var inputFocused: Bool

    var body: some View {
        let conversation = panel.conversation
        let anchor = conversation?.anchor ?? panel.draftAnchor
        VStack(spacing: 0) {
            header(conversation)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let anchor {
                            QuoteView(anchor: anchor, color: PL.accent).padding(.horizontal, 14).padding(.vertical, 12).card()
                        } else {
                            Text("논문 전체에 대한 질문").font(.system(size: 12)).foregroundStyle(PL.subtle)
                        }
                        ForEach(conversation?.messages ?? []) { message in
                            MessageView(accounts: store.accounts, message: message, isLast: message.id == conversation?.messages.last?.id,
                                        saved: panel.notes.memos.contains { $0.messageID == message.id })
                        }
                        if let id = conversation?.id, panel.busyConversationID == id {
                            VStack(alignment: .leading, spacing: 8) {
                                if !panel.streamText.isEmpty {
                                    Text(panel.streamText).font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(PL.text)
                                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                                HStack(spacing: 7) {
                                    ProgressView().controlSize(.small)
                                    Text(store.askAgent.displayName + "가 답하는 중").font(.system(size: 11.5)).foregroundStyle(PL.muted)
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .card()
                        }
                        if conversation == nil {
                            Text(anchor == nil ? "아래에 질문을 적으면 논문 내용을 바탕으로 답합니다."
                                               : "고른 문장에 대해 궁금한 것을 아래에 적으세요.")
                                .font(.system(size: 12.5)).foregroundStyle(PL.muted)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: panel.streamText) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: conversation?.messages.count) { _, _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            }
            inputBar
        }
        .onChange(of: panel.focusInputToken) { _, _ in inputFocused = true }
        .onAppear { if panel.focusInputToken > 0 { inputFocused = true } }
    }

    private func header(_ conversation: Conversation?) -> some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(panel.notes.conversations.reversed()) { c in
                    Button(title(of: c)) { store.showConversation(c.id) }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(conversation.map(title(of:)) ?? "새 질문").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if !panel.notes.conversations.isEmpty { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(PL.subtle) }
                }
                .foregroundStyle(PL.text)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .disabled(panel.notes.conversations.isEmpty)
            .help("다른 질문 보기")
            Spacer(minLength: 4)
            if let conversation {
                Button { store.deleteConversation(conversation.id) } label: { Label("질문 삭제", systemImage: "trash") }
                    .buttonStyle(IconStyle(size: 28)).help("이 질문과 답 삭제")
            }
            Button { store.startQuestion(anchor: nil) } label: { Label("새 질문", systemImage: "square.and.pencil") }
                .buttonStyle(IconStyle(size: 28)).help("논문 전체에 새 질문")
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .padding(.bottom, 8)
    }

    private func title(of c: Conversation) -> String {
        let first = c.messages.first { $0.role == .user }?.text ?? "질문"
        return String(first.prefix(40))
    }

    private var inputBar: some View {
        let empty = panel.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            TextField("", text: $panel.input,
                      prompt: Text(panel.conversation == nil ? "질문하기" : "이어서 질문하기").foregroundStyle(PL.subtle), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .foregroundStyle(PL.text)
                .lineLimit(1...6)
                .focused($inputFocused)
                .onSubmit { store.sendQuestion() }
                .padding(.horizontal, 4)
            HStack {
                Menu {
                    Picker("답할 에이전트", selection: Binding(get: { store.askAgent }, set: { store.askAgent = $0 })) {
                        ForEach(AskAgent.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 5) {
                        Text(store.askAgent.displayName)
                        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(PL.subtle)
                    }
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(PlainCardStyle(height: 26))
                .fixedSize()
                .help("답할 에이전트")
                Spacer()
                if store.isAsking {
                    Button { store.stopAsking() } label: { Image(systemName: "stop.fill").font(.system(size: 10)).frame(width: 30) }
                        .buttonStyle(GlossyStyle(height: 30, radius: 15)).help("답 중단")
                } else {
                    Button { store.sendQuestion() } label: { Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold)).frame(width: 30) }
                        .buttonStyle(GlossyStyle(height: 30, radius: 15))
                        .disabled(empty)
                        .help("보내기 (Return)")
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, 11)
        .padding(.bottom, 8)
        .nested(inner: 14, pad: 5)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }
}

struct MessageView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var accounts: AccountsModel
    let message: ChatMessage
    let isLast: Bool
    let saved: Bool

    var body: some View {
        if message.role == .user {
            Text(message.text).font(.system(size: 13.5, weight: .semibold)).lineSpacing(3).foregroundStyle(PL.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                if !message.text.isEmpty {
                    Text(message.text).font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(PL.text)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if let error = message.error {
                    Text(error).font(.system(size: 12.5)).foregroundStyle(PL.warn).fixedSize(horizontal: false, vertical: true)
                    if isLast, let account = AskAgent(rawValue: message.agent)?.account, accounts.refused.contains(account) {
                        Button("로그인") { store.openAccounts(signIn: account) }
                            .buttonStyle(PlainCardStyle(height: 28))
                    }
                }
                HStack(spacing: 8) {
                    Text((AskAgent(rawValue: message.agent)?.displayName ?? message.agent) + "의 답")
                        .font(.system(size: 11)).foregroundStyle(PL.text2)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(PL.pill, in: Capsule())
                    Spacer()
                    if !message.text.isEmpty {
                        Button(saved ? "메모에 저장됨" : "메모로 저장") { store.saveAnswerAsMemo(message.id) }
                            .buttonStyle(PlainCardStyle(height: 26)).disabled(saved)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }
}
