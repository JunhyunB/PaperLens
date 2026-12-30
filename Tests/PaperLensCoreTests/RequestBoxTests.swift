import XCTest
@testable import PaperLensCore

final class RequestBoxTests: XCTestCase {
    private var root: URL!
    private var box: RequestBox!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("requestbox-\(UUID().uuidString)", isDirectory: true)
        box = RequestBox(root: root)
        try box.prepare()
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testRequestIsPendingUntilAnswered() throws {
        let r = AddRequest(input: "2404.16130", folder: "Unlearning")
        try box.send(r)
        XCTAssertEqual(box.pending().map(\.input), ["2404.16130"])
        XCTAssertEqual(box.pending().first?.folder, "Unlearning")
        box.answer(r.id, AddReply(state: .importing))
        XCTAssertTrue(box.pending().isEmpty)
        XCTAssertEqual(box.reply(to: r.id)?.isFinal, false)
        box.answer(r.id, AddReply(state: .added, paperID: "2404.16130", title: "T"))
        XCTAssertEqual(box.reply(to: r.id)?.title, "T")
        XCTAssertEqual(box.reply(to: r.id)?.isFinal, true)
    }

    func testOldestFirstAndExpired() throws {
        let now = Date()
        try box.send(AddRequest(input: "new", createdAt: now))
        try box.send(AddRequest(input: "old", createdAt: now.addingTimeInterval(-60)))
        try box.send(AddRequest(input: "expired", createdAt: now.addingTimeInterval(-RequestBox.lifetime - 1)))
        XCTAssertEqual(box.pending(now: now).map(\.input), ["old", "new"])
    }

    func testNoAnswerAfterTheCommandLeft() throws {
        let r = AddRequest(input: "x")
        try box.send(r)
        try FileManager.default.createDirectory(at: box.attachments(r.id), withIntermediateDirectories: true)
        box.close(r.id, keepAttachments: true)
        box.answer(r.id, AddReply(state: .added))
        XCTAssertNil(box.reply(to: r.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: box.attachments(r.id).path))
        box.clean(now: Date().addingTimeInterval(RequestBox.lifetime + 60))
        XCTAssertFalse(FileManager.default.fileExists(atPath: box.attachments(r.id).path))
    }

    func testRunningApp() throws {
        XCTAssertNil(box.runningApp())
        try box.announce(pid: ProcessInfo.processInfo.processIdentifier, version: "1")
        XCTAssertEqual(box.runningApp()?.version, "1")
        box.withdraw()
        XCTAssertNil(box.runningApp())
    }

    func testFolderByName() {
        var f = LibraryFolders()
        f.addFolder(name: "Unlearning")
        f.addFolder(name: "해석가능성")
        XCTAssertEqual(f.folder(named: " unlearning ")?.name, "Unlearning")
        XCTAssertEqual(f.folder(named: "해석가능성".decomposedStringWithCanonicalMapping)?.name, "해석가능성")
        XCTAssertNil(f.folder(named: "SAE"))
    }

    /// library.json written before the type moved to the core library must keep loading.
    func testLibraryEntryFormat() throws {
        let json = #"[{"addedAt":"2026-12-24T06:00:00Z","directoryName":"d","done":3,"failed":0,"id":"a","status":{"ready":{}},"title":"T","total":3,"web":true},{"addedAt":"2026-12-24T06:00:00Z","directoryName":"d","done":0,"failed":0,"id":"b","status":{"failed":{"_0":"x"}},"title":"U","total":0}]"#
        try Data(json.utf8).write(to: root.appendingPathComponent(LibraryEntry.fileName))
        let all = LibraryEntry.loadAll(from: root)
        XCTAssertEqual(all.map(\.progressText), ["Translated", "Failed: x"])
        XCTAssertEqual(all.first?.web, true)
    }
}
