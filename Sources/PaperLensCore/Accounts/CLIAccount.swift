import Foundation

/// A sign-in PaperLens uses through a command-line tool. The tool signs in by itself in the browser and keeps
/// the result; the app only starts that command and asks for the state, so it never sees a password or token.
public enum CLIAccount: String, CaseIterable, Identifiable, Sendable {
    case claude, gpt, gemini

    public var id: String { rawValue }

    public init(providerID: String) { self = providerID == "codex-cli" ? .gpt : .claude }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .gpt: return "GPT"
        case .gemini: return "Gemini"
        }
    }

    /// The tool behind the account, as its maker names it.
    public var toolName: String {
        switch self {
        case .claude: return "Claude CLI"
        case .gpt: return "Codex CLI"
        case .gemini: return "Antigravity CLI"
        }
    }

    public var command: String {
        switch self {
        case .claude: return "claude"
        case .gpt: return "codex"
        case .gemini: return "agy"
        }
    }

    /// `codex login` deletes the saved login the moment it starts (checked 2026-12-24), so giving up halfway
    /// signs the person out. Claude keeps the old one until the new one is there; Antigravity is not known.
    public var signInDropsOldLogin: Bool { self != .claude }

    var signInArguments: [String] { self == .claude ? ["auth", "login"] : ["login"] }

    var statusArguments: [String] {
        switch self {
        case .claude: return ["auth", "status", "--json"]
        case .gpt: return ["login", "status"]
        case .gemini: return ["login", "--status"]
        }
    }

    public struct Status: Equatable, Sendable {
        public var installed: Bool
        /// nil = the tool did not say (an older version without the command).
        public var signedIn: Bool?
        public var email: String?
        public var plan: String?
        public var expiresAt: Date?

        public init(installed: Bool = true, signedIn: Bool? = nil, email: String? = nil, plan: String? = nil, expiresAt: Date? = nil) {
            self.installed = installed; self.signedIn = signedIn; self.email = email; self.plan = plan; self.expiresAt = expiresAt
        }
    }

    /// The maker's page on installing the tool.
    public var installGuide: URL {
        switch self {
        case .claude: return URL(string: "https://code.claude.com/docs/en/setup")!
        case .gpt: return URL(string: "https://developers.openai.com/codex/cli")!
        case .gemini: return URL(string: "https://antigravity.google/docs/cli/install")!
        }
    }

    public func executable(override: String? = nil) -> URL? { CLILocator.find(command, override: override) }

    public func status(override: String? = nil) async -> Status {
        guard let exe = executable(override: override) else { return Status(installed: false) }
        guard let r = try? await CLIRunner.run(executable: exe, arguments: statusArguments, workingDirectory: Self.workDirectory, timeout: 20),
              !r.timedOut else { return Status() }
        return parseStatus(stdout: r.stdout, stderr: r.stderr)
    }

    func parseStatus(stdout: String, stderr: String) -> Status {
        let text = stdout + "\n" + stderr
        let lower = text.lowercased()
        switch self {
        case .claude:
            guard let o = ProviderOutputParser.firstJSONObject(in: stdout) as? [String: Any], let on = o["loggedIn"] as? Bool else { return Status() }
            guard on else { return Status(signedIn: false) }
            return Status(signedIn: true, email: o["email"] as? String,
                          plan: (o["subscriptionType"] as? String).flatMap { $0.isEmpty ? nil : $0.prefix(1).uppercased() + $0.dropFirst() },
                          expiresAt: (o["loginExpiresAt"] as? String).flatMap(Self.date))
        case .gpt:
            if lower.contains("not logged in") { return Status(signedIn: false) }
            guard lower.contains("logged in") else { return Status() }
            return Status(signedIn: true, plan: lower.contains("api key") ? L("API key") : lower.contains("chatgpt") ? "ChatGPT" : nil)
        case .gemini:
            if lower.contains("not signed in") { return Status(signedIn: false) }
            guard let r = text.range(of: "signed in as [^\\s]+", options: [.regularExpression, .caseInsensitive]) else { return Status() }
            return Status(signedIn: true, email: text[r].split(separator: " ").last.map(String.init))
        }
    }

    private static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: - Signing in

    public enum SignInError: LocalizedError, Equatable {
        case notInstalled(CLIAccount)
        case timedOut
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .notInstalled(let a): return L("The \(a.command) command was not found.")
            case .timedOut: return L("The sign-in did not finish in time. Please try again.")
            case .failed(let m): return m.isEmpty ? L("Couldn't sign in.") : L("Couldn't sign in: \(m)")
            }
        }
    }

    /// Opens the maker's sign-in page in the browser and waits until the person is done there. Cancelling the
    /// task ends the command. Throws `CancellationError` or `SignInError`.
    public func signIn(override: String? = nil, timeout: TimeInterval = 600) async throws {
        guard let exe = executable(override: override) else { throw SignInError.notInstalled(self) }
        let r: CLIResult
        do {
            r = try await CLIRunner.run(executable: exe, arguments: signInArguments, workingDirectory: Self.workDirectory, timeout: timeout)
        } catch TranslationError.cancelled {
            throw CancellationError()
        } catch {
            throw SignInError.failed(error.localizedDescription)
        }
        if r.timedOut { throw SignInError.timedOut }
        if r.exitCode != 0 { throw SignInError.failed(Self.reason(stdout: r.stdout, stderr: r.stderr)) }
    }

    /// The tool's last own words, without the long sign-in address.
    static func reason(stdout: String, stderr: String) -> String {
        func last(_ s: String) -> String? {
            s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty && !$0.contains("://") }
        }
        return String((last(stderr) ?? last(stdout) ?? "").prefix(200))
    }

    /// Away from any project folder, whose settings the tools would otherwise pick up.
    private static var workDirectory: URL { FileManager.default.temporaryDirectory }

    // MARK: - Recognising a missing login

    /// Whether a failed call failed because nobody is signed in. Only for the text of a failure: a paper may
    /// contain these words too.
    public static func looksSignedOut(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.contains("oauth token"), t.contains("expired") { return true }
        return ["not logged in", "not signed in", "please run /login", "please log in", "please sign in", "sign in again", "log in again",
                "codex login", "agy login", "run 'agy' to log in", "401 unauthorized", "authentication_error", "invalid api key",
                "authentication required", "authentication failed", "failed to authenticate"].contains { t.contains($0) }
    }
}

extension AskAgent {
    public var account: CLIAccount {
        switch self {
        case .claude: return .claude
        case .codex: return .gpt
        case .antigravity: return .gemini
        }
    }
}
