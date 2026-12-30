import XCTest
@testable import PaperLensCore

/// Texts are from real runs without a login (claude 2.1.353, codex 0.179.0, agy 1.6.4), names replaced.
final class AccountTests: XCTestCase {
    func testClaudeStatus() {
        let on = CLIAccount.claude.parseStatus(stdout: """
        {
          "loggedIn": true, "authMethod": "claude.ai", "loginExpiresAt": "2026-12-27T22:00:12.422Z",
          "email": "a@example.com", "orgName": "Lab", "subscriptionType": "team"
        }
        """, stderr: "")
        XCTAssertEqual(on.signedIn, true)
        XCTAssertEqual(on.email, "a@example.com")
        XCTAssertEqual(on.plan, "Team")
        XCTAssertEqual(on.expiresAt?.timeIntervalSince1970 ?? 0, 1798408812.422, accuracy: 0.01)
        let bare = CLIAccount.claude.parseStatus(stdout: #"{"loggedIn": true, "loginExpiresAt": null, "email": null, "subscriptionType": null}"#, stderr: "")
        XCTAssertEqual(bare, .init(signedIn: true))
        XCTAssertEqual(CLIAccount.claude.parseStatus(stdout: #"{"loggedIn": false, "authMethod": "none"}"#, stderr: "").signedIn, false)
        XCTAssertNil(CLIAccount.claude.parseStatus(stdout: "", stderr: "error: unknown command 'auth'").signedIn)
    }

    func testCodexAndAntigravityStatus() {
        XCTAssertEqual(CLIAccount.gpt.parseStatus(stdout: "", stderr: "Logged in using ChatGPT\n"), .init(signedIn: true, plan: "ChatGPT"))
        XCTAssertEqual(CLIAccount.gpt.parseStatus(stdout: "", stderr: "Logged in using an API key - sk-abc***\n"), .init(signedIn: true, plan: "API key"))
        XCTAssertEqual(CLIAccount.gpt.parseStatus(stdout: "", stderr: "Not logged in\n").signedIn, false)
        XCTAssertEqual(CLIAccount.gemini.parseStatus(stdout: "Signed in as a@example.com (Google OAuth).\n", stderr: ""), .init(signedIn: true, email: "a@example.com"))
        XCTAssertEqual(CLIAccount.gemini.parseStatus(stdout: "", stderr: "Error: not signed in; run 'agy login' to sign in\n").signedIn, false)
        XCTAssertNil(CLIAccount.gemini.parseStatus(stdout: "", stderr: "unknown command login").signedIn)
    }

    func testRecognisesAMissingLogin() {
        for text in ["Not logged in · Please run /login", "Error: Not logged in. Run `codex login` or set CODEX_API_KEY.",
                     "authentication failed or timed out", "Error: authentication required. Run 'agy' to log in, then retry.",
                     "OAuth token has expired. Please obtain a new token"] {
            XCTAssertTrue(CLIAccount.looksSignedOut(text), text)
        }
        for text in ["You've hit your limit", "stream disconnected before completion", "model not found"] {
            XCTAssertFalse(CLIAccount.looksSignedOut(text), text)
        }
        XCTAssertEqual(CLIAccount.reason(stdout: "", stderr: "Starting\nError: port in use\nhttps://auth.example/x?state=1\n"), "Error: port in use")
    }

    // MARK: - Running the command, with stand-ins

    private func tool(_ body: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pl-account-\(UUID().uuidString)")
        try ("#!/bin/bash\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.path
    }

    func testSignInResults() async throws {
        try await CLIAccount.claude.signIn(override: tool(#"[ "$*" = "auth login" ] || exit 9"#))
        try await CLIAccount.gpt.signIn(override: tool(#"[ "$*" = "login" ] || exit 9"#))
        do {
            try await CLIAccount.gpt.signIn(override: tool("echo 'Error logging in: port 1455 is in use' >&2; exit 1"))
            XCTFail("should throw")
        } catch { XCTAssertEqual(error as? CLIAccount.SignInError, .failed("Error logging in: port 1455 is in use")) }
        do {
            try await CLIAccount.gpt.signIn(override: tool("sleep 30"), timeout: 0.5)
            XCTFail("should throw")
        } catch { XCTAssertEqual(error as? CLIAccount.SignInError, .timedOut) }
    }

    /// A tool that ignores the request to stop, with a child of its own, is gone a few seconds after 취소.
    func testCancelEndsAStubbornTool() async throws {
        let pids = FileManager.default.temporaryDirectory.appendingPathComponent("pl-pids-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pids) }
        let path = try tool("trap '' TERM\nsleep 60 &\necho $$ $! > '\(pids.path)'\nwhile true; do sleep 0.2; done")
        let started = Date()
        let task = Task { try await CLIAccount.claude.signIn(override: path) }
        while !FileManager.default.fileExists(atPath: pids.path) || (try? String(contentsOf: pids, encoding: .utf8))?.contains("\n") != true {
            try await Task.sleep(for: .milliseconds(50))
        }
        task.cancel()
        do { try await task.value; XCTFail("should throw") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 8)
        for pid in try String(contentsOf: pids, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap({ Int32($0) }) {
            // A killed child keeps its number until launchd collects it, a moment later on a busy machine.
            for _ in 0..<20 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(kill(pid, 0), -1, "\(pid) is still running")
        }
    }

    // MARK: - Translation without a login

    private struct SignedOut: TranslationProvider {
        let id = "t", displayName = "t"
        let model: String? = nil
        func healthCheck() async -> ProviderHealth { ProviderHealth(installed: true) }
        func completeJSON(instructions: String, input: String, schema: String) async throws -> Any { throw TranslationError.authExpired("x") }
        func translate(_ request: TranslationRequest) async throws -> [ParagraphOutput] { throw TranslationError.authExpired("x") }
    }

    func testTranslationStopsAndLeavesTheRestUntouched() async throws {
        func p(_ i: Int) -> Paragraph { Paragraph(id: "p\(i)", sentences: [Sentence(id: "p\(i).s1", text: "This is paragraph number \(i).")]) }
        let section = Section(id: "S1", level: 1, blocks: (1...30).map { .paragraph(p($0)) })
        let paper = Paper(id: "x", source: .arxivHTML, arxivId: nil, title: p(0), authors: [], abstract: nil, sections: [section], inlineMath: [:],
                          meta: PaperMeta(extractorVersion: "t"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pl-run-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = PaperDocument(paper: paper)
        let runner = TranslationRunner(document: doc, directory: dir, providerFactory: { SignedOut() })
        do { _ = try await runner.run { _ in }; XCTFail("should throw") } catch { XCTAssertEqual((error as? TranslationError)?.code, "AUTH_EXPIRED") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), "nothing was written as failed")
    }

    /// A paper about logins must not look like a missing login.
    func testPaperTextIsNotMistakenForAMissingLogin() async throws {
        let path = try tool(#"cat > /dev/null; echo '{"type":"result","is_error":false,"structured_output":{"a":"not logged in, 401 unauthorized"}}'"#)
        let out = try await ClaudeCLIProvider(executableOverride: path).completeJSON(instructions: "i", input: "x", schema: "{}") as? [String: Any]
        XCTAssertEqual(out?["a"] as? String, "not logged in, 401 unauthorized")
    }
}
