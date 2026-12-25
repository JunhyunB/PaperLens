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

    /// Pipe I/O blocks for as long as the tool runs, so each pipe gets a thread of its own. Not Swift's small
    /// cooperative pool, and not GCD either: that stops at 64 threads, and with many papers at once the
    /// readers used them all up. The text then reached the tool too late, and the Claude CLI gives up when
    /// nothing arrives within 3 seconds (thousands of failed paragraphs on 2026-12-25).
    private static func onOwnThread(_ work: @escaping @Sendable () -> Void) {
        let thread = Thread(block: work)
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private static func readToEnd(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { (c: CheckedContinuation<Data, Never>) in
            onOwnThread { c.resume(returning: handle.readDataToEndOfFile()) }
        }
    }

    /// Same, but hands every complete output line over as soon as it arrives.
    private static func readLines(_ handle: FileHandle, onLine: @escaping @Sendable (String) -> Void) async -> Data {
        await withCheckedContinuation { (c: CheckedContinuation<Data, Never>) in
            onOwnThread {
                var all = Data(), pending = Data()
                while case let chunk = handle.availableData, !chunk.isEmpty {
                    all.append(chunk)
                    pending.append(chunk)
                    while let end = pending.firstIndex(of: 0x0A) {
                        onLine(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
                        pending = Data(pending[pending.index(after: end)...])
                    }
                }
                if !pending.isEmpty { onLine(String(decoding: pending, as: UTF8.self)) }
                c.resume(returning: all)
            }
        }
    }

    /// Ends the tool and whatever it started: asks first, and forces it when it is still there after 3 seconds.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        // Foundation makes a child the leader of its own process group; if that ever changes, signal only the child.
        let target = getpgid(pid) == pid ? -pid : pid
        kill(target, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if process.isRunning { kill(target, SIGKILL) } }
    }

    /// `onStdoutLine` is called on a background thread for each line while the tool is still running.
    public static func run(executable: URL, arguments: [String], stdin: String? = nil,
                           environment: [String: String] = [:], workingDirectory: URL? = nil,
                           timeout: TimeInterval, onStdoutLine: (@Sendable (String) -> Void)? = nil) async throws -> CLIResult {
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

        if let stdin {
            let handle = stdinPipe.fileHandleForWriting
            onOwnThread {
                try? handle.write(contentsOf: Data(stdin.utf8))
                try? handle.close()
            }
        }
        let outTask = Task {
            if let onStdoutLine { return await Self.readLines(stdoutPipe.fileHandleForReading, onLine: onStdoutLine) }
            return await Self.readToEnd(stdoutPipe.fileHandleForReading)
        }
        let errTask = Task { await Self.readToEnd(stderrPipe.fileHandleForReading) }

        let timer = DispatchWorkItem {
            state.lock.lock()
            let running = !state.finished
            if running { state.timedOut = true }
            state.lock.unlock()
            if running { Self.stop(process) }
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
            Self.stop(process)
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
