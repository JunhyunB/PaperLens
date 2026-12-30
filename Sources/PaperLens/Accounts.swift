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
            alert.messageText = L("Sign in to \(a.displayName) again?")
            alert.informativeText = L("You are still signed in. Signing in again removes this login first, so if you don't finish in the browser you will be left signed out. The same goes for other apps and terminals that use \(a.toolName).")
            alert.addButton(withTitle: L("Sign in again"))
            alert.addButton(withTitle: L("Cancel"))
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
            if finished, now.signedIn == false { failure = L("The sign-in did not finish. Please try again.") }
            problem[a] = failure
            NSLog("PaperLens sign-in %@: %@", a.rawValue, failure ?? (finished ? "done" : "cancelled"))
            guard finished, failure == nil else { return }
            refused.remove(a)
            AppStore.shared.refreshModels([a], force: true)
            // The person is still in the browser: bring them back to what they were doing.
            NSApp.activate(ignoringOtherApps: true)
            AppStore.shared.flash(L("Signed in to \(a.displayName)"))
            after.removeValue(forKey: a)?()
        })
    }

    func cancel(_ a: CLIAccount) { logins[a]?.task.cancel() }

    func cancelAll() { logins.values.forEach { $0.task.cancel() } }
}

extension AppStore {
    var engineAccount: CLIAccount { CLIAccount(providerID: settings.providerID) }

    /// The settings where this account is chosen. Its sign-in starts right away; when it is done the window closes, unless it was open before.
    func openAccounts(signIn account: CLIAccount? = nil) {
        guard let account else { return openSettings(.translation) }
        let wasOpen = settingsWindow.isOpen
        openSettings(account == engineAccount ? .translation : .agent)
        accounts.signInAsked(account) { [weak self] in if !wasOpen { self?.settingsWindow.close() } }
    }

    /// Notes a call that failed because nobody is signed in. Returns whether it was one.
    func noteMissingLogin(_ error: Error, account: CLIAccount) -> Bool {
        if case .authExpired = error as? TranslationError {} else if case .signIn = error as? AskError {} else { return false }
        accounts.refused.insert(account)
        return true
    }
}

/// The state of one sign-in, with the button that fits it.
struct SignInLine: View {
    @ObservedObject var accounts: AccountsModel
    let account: CLIAccount
    @Environment(\.overCard) private var over

    private enum State { case busy, checking, missing, problem(String), out, expired, unknown, ending(Date), signedIn }

    private var state: State {
        if accounts.signingIn.contains(account) { return .busy }
        guard let s = accounts.status[account] else { return .checking }
        if !s.installed { return .missing }
        if let p = accounts.problem[account] { return .problem(p) }
        if s.signedIn == false { return .out }
        if accounts.refused.contains(account) { return .expired }
        guard s.signedIn == true else { return .unknown }
        // Three days before the login runs out, it is worth renewing.
        if let d = s.expiresAt, d.timeIntervalSinceNow < 3 * 86400 { return .ending(d) }
        return .signedIn
    }

    var body: some View {
        let state = state
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { status(state).fixedSize(); Spacer(minLength: 4); buttons(state) }
            if case .signedIn = state {
                // A narrow card: the button takes the place of the words.
                ZStack(alignment: .leading) { status(state).opacity(over ? 0 : 1); buttons(state) }
            } else {
                VStack(alignment: .leading, spacing: 4) { status(state); HStack(spacing: 10) { buttons(state) } }
            }
        }
        .font(.system(size: 11.5))
        .help(tip)
    }

    @ViewBuilder
    private func status(_ state: State) -> some View {
        HStack(spacing: 6) {
            switch state {
            case .busy, .checking: ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 8, height: 8)
            case .problem, .expired, .ending: Circle().fill(PL.warn).frame(width: 7, height: 7)
            case .signedIn: Circle().fill(PL.good).frame(width: 7, height: 7)
            default: Circle().fill(PL.subtle).frame(width: 7, height: 7)
            }
            switch state {
            case .busy: Text(L("Finish in your browser")).foregroundStyle(PL.muted)
            case .checking: Text(L("Checking...")).foregroundStyle(PL.muted)
            case .missing: Text(L("Not installed")).foregroundStyle(PL.muted)
            case .problem(let p): Text(p).foregroundStyle(PL.warn).fixedSize(horizontal: false, vertical: true)
            case .out: Text(L("Not signed in")).foregroundStyle(PL.muted)
            case .expired: Text(L("Session expired")).fontWeight(.semibold).foregroundStyle(PL.warn)
            case .unknown: Text(L("Sign-in unknown")).foregroundStyle(PL.muted)
            case .ending(let d): Text(L("Expires \(d.formatted(Self.day))")).fontWeight(.semibold).foregroundStyle(PL.warn)
            case .signedIn: Text(L("Signed in")).foregroundStyle(PL.muted)
            }
        }
    }

    @ViewBuilder
    private func buttons(_ state: State) -> some View {
        switch state {
        case .busy:
            button(L("Open again")) { accounts.signIn(account) }.help(L("Open the sign-in page in the browser again"))
            button(L("Cancel")) { accounts.cancel(account) }
        case .checking: EmptyView()
        case .missing: button(L("How to install")) { NSWorkspace.shared.open(account.installGuide) }.help(account.installGuide.absoluteString)
        case .problem, .expired, .ending: signIn(L("Sign in again"))
        case .out, .unknown: signIn(L("Sign in"))
        case .signedIn: signIn(L("Sign in again"), quiet: true).opacity(over ? 1 : 0)
        }
    }

    private func signIn(_ title: String, quiet: Bool = false) -> some View {
        button(title, quiet: quiet) { accounts.signInAsked(account) }
            .help(L("Opens the sign-in page in your browser. PaperLens never sees or stores your password."))
    }

    private func button(_ title: String, quiet: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).fontWeight(quiet ? .regular : .semibold).contentShape(Rectangle()) }
            .buttonStyle(PressStyle()).foregroundStyle(quiet ? PL.muted : PL.accent).fixedSize()
    }

    private static var day: Date.FormatStyle { Date.FormatStyle(locale: UILanguage.current.locale).month(.abbreviated).day() }

    /// Whose login it is, and until when.
    private var tip: String {
        guard let s = accounts.status[account], s.signedIn == true else { return "" }
        return [s.email ?? s.plan, s.expiresAt.map { L("Expires \($0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: UILanguage.current.locale)))") }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}
