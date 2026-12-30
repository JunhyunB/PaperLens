import XCTest
@testable import PaperLensCore

/// Answers are cut down from real ones (claude 2.1.353 and 2.1.358, codex 0.179.0, agy 1.6.4).
final class ModelCatalogTests: XCTestCase {
    private static func claude(_ models: String) -> String {
        #"{"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"commands":[],"models":["# + models + "]}}}\n"
    }
    private static let signedIn = claude(#"""
    {"value":"default","resolvedModel":"claude-opus-5-5","displayName":"Default (recommended)","description":"Opus 5.5 · For complex work"},
    {"value":"opus","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5","description":"For complex work","supportedEffortLevels":["low","high"]},
    {"value":"fable","resolvedModel":"claude-fable-5-2","displayName":"Fable 5.2","description":""},
    {"value":"claude-fable-5-1","resolvedModel":"claude-fable-5-1","displayName":"Fable 5.1","overflow":true},
    {"value":"claude-haiku-4-5-20251001","resolvedModel":"claude-haiku-4-5-20251001","displayName":"Haiku 4.5","overflow":true}
    """#.replacingOccurrences(of: "\n", with: ""))

    func testClaudeList() throws {
        let list = try XCTUnwrap(ModelCatalog.parseClaude("{\"type\":\"system\"}\nnot json\n" + Self.signedIn))
        XCTAssertEqual(list.defaultModel, "Opus 5.5")
        XCTAssertEqual(list.models.filter { $0.current != nil }.map { "\($0.id)=\($0.current!)" }, ["opus=Opus 5.5", "fable=Fable 5.2"])
        XCTAssertEqual(list.models.filter { $0.current == nil }.map(\.id),
                       ["claude-opus-5-5", "claude-fable-5-2", "claude-fable-5-1", "claude-haiku-4-5-20251001"])
        XCTAssertEqual(list.option("claude-opus-5-5")?.displayName, "Opus 5.5")
        XCTAssertNil(list.option("claude-opus-5-6"))
        XCTAssertEqual(list.option("")?.id, "claude-opus-5-5", "the default is named by its readable name")
        XCTAssertEqual(list.efforts(for: "opus"), ["low", "high"])
        XCTAssertEqual(list.efforts(for: "claude-haiku-4-5-20251001"), [], "a model without levels")
        XCTAssertEqual(list.efforts(for: "typed-by-hand"), ["low", "high"])
        XCTAssertNil(list.effort("high", model: "claude-haiku-4-5-20251001"))
        XCTAssertEqual(list.effort("high", model: "opus"), "high")
        XCTAssertNil(ModelCatalog.parseClaude(#"{"type":"result","is_error":true,"result":"Not logged in"}"#))
        XCTAssertNil(ModelCatalog.parseClaude(""))
    }

    /// Signed out, the names come without a version.
    func testClaudeNamesWithoutVersion() throws {
        let list = try XCTUnwrap(ModelCatalog.parseClaude(Self.claude(
            #"{"value":"default","resolvedModel":"claude-opus-5-6","displayName":"Default (recommended)"},{"value":"opus","resolvedModel":"claude-opus-5-6","displayName":"Opus"}"#)))
        XCTAssertEqual(list.defaultModel, "Opus 5.6")
        XCTAssertEqual(list.option("opus")?.current, "Opus 5.6")
        XCTAssertEqual(ModelCatalog.readableName("claude-haiku-4-5-20251001"), "Haiku 4.5")
        XCTAssertEqual(ModelCatalog.readableName("claude-nova-7"), "Nova 7")
        XCTAssertEqual(ModelCatalog.readableName("claude-fable-5-2[1m]"), "Fable 5.2 [1m]")
        XCTAssertEqual(ModelCatalog.readableName("eu.anthropic.claude-opus-5-5"), "eu.anthropic.claude-opus-5-5")
    }

    func testCodexListAndEffort() throws {
        var list = try XCTUnwrap(ModelCatalog.parseCodex(Data(#"""
        {"models":[
          {"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","visibility":"list","priority":3,"default_reasoning_level":"low","supported_reasoning_levels":[{"effort":"low"},{"effort":"ultra"}]},
          {"slug":"other/model","visibility":"list","priority":1},
          {"slug":"gpt-reserve","visibility":"hide","priority":2},
          {"slug":"gpt-6.3-astra","display_name":"GPT-6.3-Astra","visibility":"list","priority":1,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"},{"effort":"persistent"}]}
        ]}
        """#.utf8)))
        XCTAssertEqual(list.models.map(\.id), ["gpt-6.3-astra", "gpt-6.2-sol", "other/model"])
        XCTAssertEqual(list.models.map(\.group), [nil, nil, "other"])
        list.defaultModel = "gpt-6.3-astra"
        XCTAssertEqual(list.effort("low", model: "gpt-6.2-sol"), "low")
        XCTAssertEqual(list.effort("low", model: ""), "medium", "a level the model does not have becomes its own default")
        XCTAssertEqual(list.effort("low", model: "typed-by-hand"), "low")
        XCTAssertNil(list.effort("", model: "gpt-6.2-sol"))
        XCTAssertNil(ModelCatalog.parseCodex(Data("error: unrecognized subcommand 'debug'".utf8)))
    }

    func testAntigravityList() throws {
        let list = try XCTUnwrap(ModelCatalog.parseAntigravity("Fetching available models...\ngemini-4-neon-high\tGemini Neon (High)\nclaude-opus-5-5-low\tClaude Opus 5.5 (Low)\ngemini-5-xenon\n"))
        XCTAssertEqual(list.models.map(\.id), ["gemini-4-neon-high", "claude-opus-5-5-low", "gemini-5-xenon"])
        XCTAssertEqual(list.models[0].displayName, "Gemini Neon (High)")
        XCTAssertEqual(list.models[2].displayName, "gemini-5-xenon")
        XCTAssertNil(list.models[0].family, "one level alone is just a name")
        XCTAssertNil(ModelCatalog.parseAntigravity("Fetching available models...\nDone\n"))
    }

    /// Antigravity lists every level as a model of its own.
    func testAntigravityLevels() throws {
        let list = try XCTUnwrap(ModelCatalog.parseAntigravity("""
        gemini-4-neon-high\tGemini Neon (High)
        gemini-4-neon-xhigh\tGemini Neon (XHigh)
        gemini-4-neon-low\tGemini Neon (Low)
        gemini-pro-orchestrator-neon\tOrchestrator (Neon)
        gemini-pro-orchestrator\tOrchestrator (Carbon)
        """))
        XCTAssertEqual(list.efforts(for: "gemini-4-neon-high"), ["low", "high", "xhigh"])
        XCTAssertEqual(list.siblings(of: "gemini-4-neon-high").map(\.id), ["gemini-4-neon-low", "gemini-4-neon-high", "gemini-4-neon-xhigh"])
        XCTAssertEqual(list.option("gemini-4-neon-high")?.shortName, "Gemini Neon")
        XCTAssertEqual(list.efforts(for: "gemini-pro-orchestrator-neon"), [])
        XCTAssertEqual(list.option("gemini-pro-orchestrator-neon")?.shortName, "Orchestrator (Neon)")
        XCTAssertEqual(list.efforts(for: ""), [])
    }

    func testListsAreKeptBetweenLaunches() throws {
        let list = try XCTUnwrap(ModelCatalog.parseClaude(Self.signedIn))
        XCTAssertEqual(try JSONDecoder().decode(ModelList.self, from: JSONEncoder().encode(list)), list)
    }

    /// The point of asking: the tool is updated, and the new model is there without touching the app.
    func testFollowsAnUpdatedTool() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pl-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("claude")
        func install(_ version: String, _ id: String) throws {
            let answer = Self.claude(#"{"value":"opus","resolvedModel":"\#(id)","displayName":"Opus"}"#)
            try "#!/bin/bash\n[ \"$1\" = --version ] && { echo '\(version) (Claude Code)'; exit; }\nread -r line; [[ $line == *initialize* ]] || exit 1\ncat <<'X'\n\(answer)X\n"
                .write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        try install("2.1.353", "claude-opus-5-5")
        let before = try await ModelCatalog.read(.claude, override: tool.path), stamp = ModelCatalog.toolStamp(.claude, override: tool.path)
        XCTAssertEqual(before.option("opus")?.current, "Opus 5.5")
        XCTAssertEqual(before.toolVersion, "2.1.353")
        XCTAssertEqual(stamp, ModelCatalog.toolStamp(.claude, override: tool.path))
        try install("3.0.0", "claude-opus-6")
        XCTAssertNotEqual(stamp, ModelCatalog.toolStamp(.claude, override: tool.path))
        let after = try await ModelCatalog.read(.claude, override: tool.path)
        XCTAssertEqual(after.option("opus")?.current, "Opus 6")
        XCTAssertNotNil(after.option("claude-opus-6"))
        XCTAssertEqual(after.toolVersion, "3.0.0")
    }

    func testMissingLogin() async throws {
        let tool = FileManager.default.temporaryDirectory.appendingPathComponent("pl-agy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tool) }
        try "#!/bin/bash\necho 'Fetching available models...' >&2\necho 'Error: Please sign in to view available models. Launch the CLI without arguments to sign in.' >&2\nexit 1\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        do {
            _ = try await ModelCatalog.read(.gemini, override: tool.path)
            XCTFail("no list expected")
        } catch { XCTAssertEqual(error as? ModelListError, .signIn(.gemini)) }
    }

    func testEffortAsBars() {
        let codex = ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"]
        XCTAssertEqual(EffortMark("low", of: codex), .bars(count: 4, filled: 1))
        XCTAssertEqual(EffortMark("xhigh", of: codex), .bars(count: 4, filled: 4))
        XCTAssertEqual(EffortMark("max", of: codex), .name("max"))
        XCTAssertEqual(EffortMark("none", of: ["none", "low", "high"]), .bars(count: 2, filled: 0))
        XCTAssertEqual(EffortMark(nil, of: codex), .name("default"))
        XCTAssertEqual(EffortMark("new-level", of: codex), .name("new-level"))
        XCTAssertNil(EffortMark("high", of: []))
    }

    func testEveryToolHasItsLogo() {
        for a in AskAgent.allCases { XCTAssertTrue(FileManager.default.fileExists(atPath: a.logo?.path ?? ""), a.rawValue) }
    }
}
