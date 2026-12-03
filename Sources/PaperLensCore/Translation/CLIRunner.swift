import Foundation

public struct CLIResult: Sendable {
    public var stdout: String
    public var stderr: String
    public var exitCode: Int32
    public var timedOut: Bool
    public var duration: TimeInterval
}

/// Runs a command-line tool as a child process with stdin, timeout and cancellation support.
public enum CLIRunner {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var finished = false
        var timedOut = false
        var continuation: CheckedContinuation<Void, Never>?
    }

    private static func readToEnd(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { (c: CheckedContinuation<Data, Never>) in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: handle.readDataToEndOfFile()) }
        }
    }

    public static func run(executable: URL, arguments: [String], stdin: String? = nil,
                           environment: [String: String] = [:], workingDirectory: URL? = nil,
                           timeout: TimeInterval) async throws -> CLIResult {
        // A child that exits before reading its stdin would otherwise kill this process with SIGPIPE
        // (no crash report). With the signal ignored the write just fails and the call reports an error.
        signal(SIGPIPE, SIG_IGN)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        // Allow running from inside another Claude Code / Codex session.
        for key in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT"] { env.removeValue(forKey: key) }
        for (k, v) in environment { env[k] = v }
        env["PATH"] = CLILocator.augmentedPATH(env["PATH"])
        process.environment = env
        if let workingDirectory { process.currentDirectoryURL = workingDirectory }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = stdin == nil ? FileHandle.nullDevice : stdinPipe

        let state = State()
        process.terminationHandler = { _ in
            state.lock.lock()
            state.finished = true
            let c = state.continuation
            state.continuation = nil
            state.lock.unlock()
            c?.resume()
        }

        let start = Date()
        try process.run()

        // Pipe I/O blocks, so it runs on GCD threads, never on Swift's small cooperative pool: with
        // several CLI calls at once the blocked readers used to starve the stdin writer, and the Claude
        // CLI gives up when no stdin arrives within 3 seconds.
        if let stdin {
            let handle = stdinPipe.fileHandleForWriting
            DispatchQueue.global(qos: .userInitiated).async {
                try? handle.write(contentsOf: Data(stdin.utf8))
                try? handle.close()
            }
        }
        let outTask = Task { await Self.readToEnd(stdoutPipe.fileHandleForReading) }
        let errTask = Task { await Self.readToEnd(stderrPipe.fileHandleForReading) }

        let timer = DispatchWorkItem {
            state.lock.lock()
            let running = !state.finished
            if running { state.timedOut = true }
            state.lock.unlock()
            if running {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)

        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                state.lock.lock()
                if state.finished {
                    state.lock.unlock()
                    c.resume()
                } else {
                    state.continuation = c
                    state.lock.unlock()
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        timer.cancel()

        let stdout = String(decoding: await outTask.value, as: UTF8.self)
        let stderr = String(decoding: await errTask.value, as: UTF8.self)
        if Task.isCancelled { throw TranslationError.cancelled }
        return CLIResult(stdout: stdout, stderr: stderr, exitCode: process.terminationStatus,
                         timedOut: state.timedOut, duration: Date().timeIntervalSince(start))
    }
}

/// Finds CLI executables for a GUI app whose PATH does not include shell additions.
public enum CLILocator {
    public static let candidateDirectories: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.volta/bin",
            "\(home)/.bun/bin",
            "/usr/bin",
        ]
    }()

    public static func augmentedPATH(_ existing: String?) -> String {
        var parts = (existing ?? "").split(separator: ":").map(String.init)
        for dir in candidateDirectories where !parts.contains(dir) { parts.append(dir) }
        return parts.joined(separator: ":")
    }

    /// `override` is a user-configured path; otherwise candidate directories, then nvm.
    public static func find(_ name: String, override: String? = nil) -> URL? {
        let fm = FileManager.default
        if let override, !override.isEmpty {
            let expanded = (override as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) { return URL(fileURLWithPath: expanded) }
        }
        for dir in augmentedPATH(ProcessInfo.processInfo.environment["PATH"]).split(separator: ":") {
            let path = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        let nvm = fm.homeDirectoryForCurrentUser.appendingPathComponent(".nvm/versions/node")
        if let versions = try? fm.contentsOfDirectory(atPath: nvm.path) {
            for v in versions.sorted().reversed() {
                let path = nvm.appendingPathComponent("\(v)/bin/\(name)").path
                if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
            }
        }
        return nil
    }
}
