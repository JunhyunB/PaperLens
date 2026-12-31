import AVFoundation
import Foundation
import Speech

/// The voice of summary videos: a text-to-speech model from Hugging Face (`NarrationVoice`), run on this Mac by narrate.py
/// in a Python environment of its own (`<library>/voice`). The first use builds that environment with `uv` and downloads the
/// model; the text itself never leaves the Mac.
public struct Narrator: Sendable {
    static let python = "cpython-3.12-macos-aarch64-none"

    public enum Step: Equatable, Sendable {
        case installing
        /// Bytes so far, bytes in all.
        case downloading(Double, Double)
        case loading
        case speaking(Int, Int)
    }

    public enum Failure: LocalizedError, Equatable {
        case noUV, notAppleSilicon, install(String), speech(String)
        /// What to type in Terminal. The panel shows it with a button that copies it.
        public var command: String? { self == .noUV ? "brew install uv" : nil }
        public var reason: String { self == .noUV ? L("Making the voice needs uv. Install it with this command in Terminal, then try again.") : errorDescription ?? "" }
        public var errorDescription: String? {
            switch self {
            case .noUV: return reason + "\n\n" + (command ?? "")
            case .notAppleSilicon: return L("The voice model runs only on a Mac with Apple silicon.")
            case .install(let why): return L("Couldn't install the voice tools: \(why)")
            case .speech(let why): return L("Couldn't make the voice: \(why)")
            }
        }
    }

    struct Line: Encodable, Sendable {
        var id: String
        var text: String
        var takes: [Int] = [0]
    }
    struct Take: Hashable, Sendable {
        var id: String
        var number: Int
        var seconds: Double
        /// Syllables a second.
        var pace: Double
        var file: URL
    }

    /// `<library>/voice`
    let directory: URL
    public let voice: NarrationVoice
    public init(directory: URL, voice: NarrationVoice = .standard) { self.directory = directory; self.voice = voice }

    private var environment: URL { directory.appendingPathComponent("venv", isDirectory: true) }
    private var interpreter: URL { environment.appendingPathComponent("bin/python") }
    private var stamp: URL { directory.appendingPathComponent("installed") }

    private static func resource(_ name: String) throws -> URL {
        guard let folder = Bundle.module.url(forResource: "Voice", withExtension: nil) else { throw Failure.install(L("The app does not contain the voice tools")) }
        return folder.appendingPathComponent(name)
    }

    /// The environment is there and holds what this version of the app asks for.
    public var isInstalled: Bool {
        guard let list = try? Data(contentsOf: Self.resource("requirements.txt")), let mark = try? String(contentsOf: stamp, encoding: .utf8) else { return false }
        return mark == Hashing.sha256(list) && FileManager.default.isExecutableFile(atPath: interpreter.path)
    }

    /// The voice's model is in the Hugging Face cache already.
    public var hasModel: Bool {
        let env = ProcessInfo.processInfo.environment, home = FileManager.default.homeDirectoryForCurrentUser
        let cache = env["HF_HUB_CACHE"].map { URL(fileURLWithPath: $0) } ?? (env["HF_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".cache/huggingface")).appendingPathComponent("hub")
        let folder = cache.appendingPathComponent("models--" + voice.model.replacing("/", with: "--") + "/snapshots/" + voice.revision)
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("model.safetensors").path)
    }

    /// What would keep the voice from being made, asked before an agent spends anything on the script.
    func check() throws {
        #if !arch(arm64)
        throw Failure.notAppleSilicon
        #else
        if !isInstalled, CLILocator.find("uv") == nil { throw Failure.noUV }
        #endif
    }

    func install() async throws {
        #if !arch(arm64)
        throw Failure.notAppleSilicon
        #else
        guard let uv = CLILocator.find("uv") else { throw Failure.noUV }
        let fm = FileManager.default, list = try Self.resource("requirements.txt")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fm.removeItem(at: stamp)
        if fm.fileExists(atPath: environment.path) { try fm.removeItem(at: environment) }
        func run(_ arguments: [String]) async throws {
            let r = try await CLIRunner.run(executable: uv, arguments: arguments, environment: ["UV_NO_PROGRESS": "1"], workingDirectory: directory, timeout: 3600)
            if r.exitCode != 0 { throw Failure.install(String(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))) }
        }
        // Named in full: the first Python on the PATH may be an Intel one, which cannot run MLX.
        try await run(["venv", "--no-project", "--python", Self.python, environment.path])
        try await run(["pip", "install", "--python", interpreter.path, "--require-hashes", "-r", list.path])
        try Hashing.sha256(Data(contentsOf: list)).write(to: stamp, atomically: true, encoding: .utf8)
        #endif
    }

    /// Reads every line, listens to it, and reads again what came out wrong. Answers one file per line, in order.
    public func read(_ texts: [String], into folder: URL, onStep: @escaping @Sendable (Step) -> Void) async throws -> [(file: URL, seconds: Double)] {
        if !isInstalled { onStep(.installing); try await install() }
        let lines = texts.enumerated().map { Line(id: "line\($0.offset + 1)", text: $0.element) }
        onStep(.loading)
        var best: [String: (take: Take, quality: Double)] = [:]
        let text = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0.text) })
        func keep(_ takes: [Take]) async {
            for t in takes {
                let q = await Self.quality(t, text: text[t.id] ?? "")
                if q > best[t.id]?.quality ?? -1 { best[t.id] = (t, q) }
            }
        }
        await keep(try await speak(lines, into: folder, onStep: onStep))
        let again = lines.filter { best[$0.id]?.quality ?? 0 < Self.good }.map { Line(id: $0.id, text: $0.text, takes: [1, 2]) }
        if !again.isEmpty { await keep(try await speak(again, into: folder) { _ in }) }
        return try lines.map { line in
            guard let b = best[line.id] else { throw Failure.speech(L("A line could not be read: \(line.text)")) }
            return (b.take.file, b.take.seconds)
        }
    }

    private struct Job: Encodable {
        var model: String, revision: String, voice: String?, language: String?, temperature: Double?, tokensPerSecond: Double?, syllables: Double?, slack: Double?
        var tempo: Double, mark: String, out: String, lines: [Line]
    }
    private struct Event: Decodable {
        var event: String, id: String?, take: Int?, seconds: Double?, pace: Double?, done: Double?, total: Double?, text: String?
    }
    private final class Takes: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Take] = [], failure: String?
        func add(_ t: Take) -> Int { lock.withLock { list.append(t); return Set(list.map(\.id)).count } }
        func fail(_ why: String) { lock.withLock { failure = why } }
        var all: [Take] { lock.withLock { list } }
        var why: String? { lock.withLock { failure } }
    }

    private func speak(_ lines: [Line], into folder: URL, onStep: @escaping @Sendable (Step) -> Void) async throws -> [Take] {
        // Written by the worker once the model is complete here: from then on no network is needed.
        let mark = directory.appendingPathComponent("models/\(voice.id).ok")
        let job = Job(model: voice.model, revision: voice.revision, voice: voice.speaker, language: voice.language, temperature: voice.temperature,
                      tokensPerSecond: voice.tokensPerSecond, syllables: voice.syllables, slack: voice.slack, tempo: voice.tempo, mark: mark.path, out: folder.path, lines: lines)
        let takes = Takes(), count = lines.count
        let result = try await CLIRunner.run(
            executable: interpreter, arguments: [Self.resource("narrate.py").path], stdin: String(decoding: JSONEncoder().encode(job), as: UTF8.self),
            environment: ["PYTHONDONTWRITEBYTECODE": "1", "TOKENIZERS_PARALLELISM": "false", "HF_HUB_DISABLE_TELEMETRY": "1"], workingDirectory: directory, timeout: 4 * 3600
        ) { line in
            guard let e = try? JSONDecoder().decode(Event.self, from: Data(line.utf8)) else { return }
            switch e.event {
            case "download": onStep(.downloading(e.done ?? 0, e.total ?? 1))
            case "ready": onStep(.speaking(0, count))
            case "line":
                guard let id = e.id, let n = e.take, let seconds = e.seconds else { return }
                onStep(.speaking(takes.add(Take(id: id, number: n, seconds: seconds, pace: e.pace ?? 0, file: folder.appendingPathComponent("\(id).\(n).wav"))), count))
            case "error": takes.fail(e.text ?? "")
            default: break
            }
        }
        if result.exitCode != 0 || result.timedOut { throw Failure.speech(takes.why ?? String(result.stderr.suffix(300))) }
        return takes.all
    }

    // MARK: Listening

    /// Takes at least this good are kept without another try.
    static let good = 0.82

    /// How well a take says its text, 0...1: by what this Mac hears in it, or only by its pace where it cannot listen.
    private static func quality(_ take: Take, text: String) async -> Double {
        let paced = (3.2...8.2).contains(take.pace) ? 1.0 : 0.5
        guard let heard = await heard(take.file) else { return paced }
        return paced * likeness(said: text, heard: heard)
    }

    /// 1: the same syllables. What the recogniser writes as digits and letters is read out first; words it writes in
    /// Latin letters ("Transformer") hide syllables that nobody can compare, so as many may be missing.
    static func likeness(said: String, heard: String) -> Double {
        let (text, hidden) = readOut(heard)
        let a = Storyboard.hangul(said), b = Storyboard.hangul(text)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let shared = Storyboard.kept(of: a, in: b) * Double(a.count)
        let missing = max(0, Double(a.count) - shared - hidden), extra = Double(b.count) - shared
        return max(0, 1 - (missing + extra) / Double(max(a.count, b.count)))
    }

    /// What this Mac hears in a Korean recording; nil when it cannot listen (before macOS 26, or without its Korean model).
    static func heard(_ file: URL) async -> String? {
        guard #available(macOS 26, *) else { return nil }
        guard await SpeechTranscriber.installedLocales.contains(where: { $0.language.languageCode?.identifier == "ko" }) else { return nil }
        let listener = SpeechTranscriber(locale: Locale(identifier: "ko-KR"), transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        let analyzer = SpeechAnalyzer(modules: [listener])
        do {
            let sound = try AVAudioFile(forReading: file)
            async let words = listener.results.reduce(into: "") { $0 += String($1.text.characters) }
            if let end = try await analyzer.analyzeSequence(from: sound) { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
            return try await words
        } catch { return nil }
    }
}
