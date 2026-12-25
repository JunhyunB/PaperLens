import SwiftUI
import AppKit
import PaperLensCore

/// The state of the three sign-ins and the ones going on right now.
@MainActor
final class AccountsModel: ObservableObject {
    @Published private(set) var status: [CLIAccount: CLIAccount.Status] = [:]
    @Published private(set) var checking: Set<CLIAccount> = []
    @Published private(set) var signingIn: Set<CLIAccount> = []
    @Published private(set) var problem: [CLIAccount: String] = [:]
    /// Accounts whose last call failed for want of a login, whatever the tool says about its state.
    @Published var refused: Set<CLIAccount> = []

    private var logins: [CLIAccount: (id: UUID, task: Task<Void, Never>)] = [:]
    /// What to do once an account is signed in; kept when the page is opened again.
    private var after: [CLIAccount: () -> Void] = [:]

    private func path(_ a: CLIAccount) -> String? { AppStore.shared.settings.cliPath(a) }

    func refresh(_ accounts: [CLIAccount] = CLIAccount.allCases) {
        for a in accounts where !checking.contains(a) && !signingIn.contains(a) {
            checking.insert(a)
            let path = path(a)
            Task {
                let s = await a.status(override: path)
                status[a] = s
                checking.remove(a)
            }
        }
    }

    /// The button: asks first where starting over would throw away a login that still works.
    func signInAsked(_ a: CLIAccount, then done: (() -> Void)? = nil) {
        if a.signInDropsOldLogin, status[a]?.signedIn == true, !refused.contains(a) {
            let alert = NSAlert()
            alert.messageText = "\(a.displayName)에 다시 로그인할까요?"
            alert.informativeText = "지금 로그인이 살아 있습니다. 다시 로그인을 시작하면 이 로그인이 먼저 지워져서, 브라우저에서 끝까지 마치지 않으면 로그아웃된 상태로 남을 수 있습니다. \(a.toolName)를 쓰는 다른 앱과 터미널에도 똑같이 적용됩니다."
            alert.addButton(withTitle: "다시 로그인")
            alert.addButton(withTitle: "취소")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        after[a] = done
        signIn(a)
    }

    /// Starts the tool's own sign-in; called again while one is waiting, it starts over (the page opens again).
    func signIn(_ a: CLIAccount) {
        let previous = logins[a]?.task
        previous?.cancel()
        let id = UUID(), path = path(a)
        problem[a] = nil
        signingIn.insert(a)
        logins[a] = (id, Task {
            // The old command must be gone first: it holds the port the browser comes back to.
            await previous?.value
            var failure: String?
            var finished = false
            do {
                try Task.checkCancellation()
                try await a.signIn(override: path)
                finished = true
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
            guard logins[a]?.id == id else { return }
            // Its own task: this one may have been cancelled, and then the question would be too.
            let now = await Task { await a.status(override: path) }.value
            guard logins[a]?.id == id else { return }
            logins[a] = nil
            signingIn.remove(a)
            status[a] = now
            if finished, now.signedIn == false { failure = "로그인이 끝나지 않았습니다. 다시 눌러 주세요." }
            problem[a] = failure
            NSLog("PaperLens sign-in %@: %@", a.rawValue, failure ?? (finished ? "done" : "cancelled"))
            guard finished, failure == nil else { return }
            refused.remove(a)
            AppStore.shared.refreshModels([a], force: true)
            // The person is still in the browser: bring them back to what they were doing.
            NSApp.activate(ignoringOtherApps: true)
            AppStore.shared.flash("\(a.displayName) 로그인 완료")
            after.removeValue(forKey: a)?()
        })
    }

    func cancel(_ a: CLIAccount) { logins[a]?.task.cancel() }

    func cancelAll() { logins.values.forEach { $0.task.cancel() } }
}

extension AppStore {
    var engineAccount: CLIAccount { CLIAccount(providerID: settings.providerID) }

    /// The accounts window; with an account, its sign-in starts right away and the window closes when it is done.
    func openAccounts(signIn account: CLIAccount? = nil) {
        showAccounts = true
        guard let account else { return }
        accounts.signInAsked(account) { [weak self] in self?.showAccounts = false }
    }

    /// Notes a call that failed because nobody is signed in. Returns whether it was one.
    func noteMissingLogin(_ error: Error, account: CLIAccount) -> Bool {
        if case .authExpired = error as? TranslationError {} else if case .signIn = error as? AskError {} else { return false }
        accounts.refused.insert(account)
        return true
    }
}

/// One account: what it is for, whether it is signed in, and the button.
struct AccountRow: View {
    @ObservedObject var accounts: AccountsModel
    let account: CLIAccount

    var body: some View {
        let status = accounts.status[account]
        let busy = accounts.signingIn.contains(account)
        HStack(spacing: 12) {
            Group {
                if busy || (status == nil && accounts.checking.contains(account)) {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().fill(color).frame(width: 8, height: 8)
                }
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(account.displayName).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(PL.text)
                    Text(use).font(.system(size: 11.5)).foregroundStyle(PL.subtle)
                }
                Text(line).font(.system(size: 12)).foregroundStyle(warns ? PL.warn : PL.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(line)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if busy {
                    Button("다시 열기") { accounts.signIn(account) }.help("로그인 페이지를 브라우저에 다시 엽니다")
                    Button("취소") { accounts.cancel(account) }
                } else if status?.installed == false {
                    Button("설치 안내") { NSWorkspace.shared.open(account.installGuide) }
                        .help(account.installGuide.absoluteString)
                } else {
                    Button(status?.signedIn == true ? "다시 로그인" : "로그인") { accounts.signInAsked(account) }
                        .disabled(status == nil)
                        .help("브라우저에서 로그인합니다")
                }
            }
            .buttonStyle(PlainCardStyle(height: 28))
            .fixedSize()
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(account.displayName) 계정")
    }

    private var use: String { (account == .gemini ? "질문" : "번역과 질문") + " · " + account.toolName }

    /// Three days before the login runs out, it is worth renewing.
    private var expiresSoon: Bool {
        accounts.status[account]?.expiresAt.map { $0.timeIntervalSinceNow < 3 * 86400 } ?? false
    }

    private var warns: Bool {
        if accounts.signingIn.contains(account) { return false }
        guard let s = accounts.status[account] else { return false }
        return accounts.problem[account] != nil || !s.installed || s.signedIn == false || accounts.refused.contains(account) || expiresSoon
    }

    private var color: Color {
        guard let s = accounts.status[account] else { return PL.subtle }
        return warns ? PL.warn : s.signedIn == true ? PL.good : PL.subtle
    }

    private var line: String {
        if accounts.signingIn.contains(account) { return "브라우저에서 로그인을 마쳐 주세요" }
        guard let s = accounts.status[account] else { return "확인 중..." }
        if !s.installed { return "이 Mac에 \(account.command) 명령이 없습니다" }
        if let p = accounts.problem[account] { return p }
        if s.signedIn == false { return "로그인이 필요합니다" }
        if accounts.refused.contains(account) { return "로그인이 만료됐습니다. 다시 로그인해 주세요" }
        guard s.signedIn == true else { return "로그인 상태를 알 수 없습니다" }
        var parts = ["로그인됨"]
        if let who = s.email ?? s.plan { parts.append(who) }
        if let d = s.expiresAt { parts.append(Self.day.string(from: d) + "에 만료") }
        return parts.joined(separator: " · ")
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "M월 d일 HH:mm"
        return f
    }()
}

/// All three accounts, opened from the engine menu or from a call that found nobody signed in.
struct AccountsSheet: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("계정 로그인").font(.system(size: 17, weight: .semibold)).tracking(-0.3).foregroundStyle(PL.text)
            Text("단추를 누르면 브라우저에 로그인 페이지가 열립니다. 비밀번호는 PaperLens에 저장되지 않습니다.")
                .font(.system(size: 12.5)).foregroundStyle(PL.muted).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)
            VStack(spacing: 0) {
                ForEach(CLIAccount.allCases) { a in
                    if a != CLIAccount.allCases.first { PL.line.frame(height: 1).padding(.leading, 42) }
                    AccountRow(accounts: store.accounts, account: a).padding(.horizontal, 14).padding(.vertical, 9)
                }
            }
            .card()
            .padding(.top, 16)
            HStack {
                Button("상태 다시 확인") { store.accounts.refresh() }.buttonStyle(PlainCardStyle())
                Spacer()
                Button { store.showAccounts = false } label: { Text("닫기").padding(.horizontal, 18) }
                    .buttonStyle(GlossyStyle(height: 32))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 20)
        }
        .frame(width: 520)
        .padding(22)
        .background(PL.chrome)
        .onAppear { store.accounts.refresh() }
    }
}
