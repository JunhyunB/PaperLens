import XCTest
@testable import PaperLensCore

final class LibraryFoldersTests: XCTestCase {
    private func ids(_ f: LibraryFolders) -> [String] {
        f.items.map { item in
            switch item {
            case .paper(let id): return id
            case .folder(let f): return "\(f.name)(\(f.papers.joined(separator: ",")))"
            }
        }
    }

    private func sample() -> (LibraryFolders, String, String) {
        var f = LibraryFolders()
        f.reconcile(with: ["a", "b", "c", "d"])
        let second = f.addFolder(name: "G", papers: ["d"])
        let first = f.addFolder(name: "F", papers: ["b", "c"])
        return (f, first, second)
    }

    func testReconcileAddsNewOnTopAndDropsGone() {
        var (f, _, _) = sample()
        XCTAssertEqual(ids(f), ["F(b,c)", "G(d)", "a"])
        f.reconcile(with: ["new", "a", "c", "d"])
        XCTAssertEqual(ids(f), ["new", "F(c)", "G(d)", "a"])
    }

    func testMovePaperBetweenFoldersAndOut() {
        var (f, F, G) = sample()
        f.movePaper("b", toFolder: G)
        XCTAssertEqual(ids(f), ["F(c)", "G(d,b)", "a"])
        f.movePaper("b", toFolder: G, at: 0)
        XCTAssertEqual(ids(f), ["F(c)", "G(b,d)", "a"])
        f.movePaper("c", toFolder: nil, at: 3)
        XCTAssertEqual(ids(f), ["F()", "G(b,d)", "a", "c"])
        f.movePaper("a", toFolder: F, at: 0)
        XCTAssertEqual(ids(f), ["F(a)", "G(b,d)", "c"])
        f.movePaper("a", toFolder: "gone")
        XCTAssertEqual(ids(f), ["F(a)", "G(b,d)", "c"], "an unknown folder changes nothing")
    }

    func testReorderInsideOneListCountsBeforeRemoval() {
        var f = LibraryFolders()
        f.reconcile(with: ["a", "b", "c"])
        f.movePaper("a", toFolder: nil, at: 2)   // dropped between b and c
        XCTAssertEqual(ids(f), ["b", "a", "c"])
        f.movePaper("c", toFolder: nil, at: 0)
        XCTAssertEqual(ids(f), ["c", "b", "a"])
        f.movePaper("b", toFolder: nil, at: 1)   // dropped where it already is
        XCTAssertEqual(ids(f), ["c", "b", "a"])
        let folder = f.addFolder(name: "F", papers: ["c", "b", "a"])
        f.movePaper("c", toFolder: folder, at: 3)
        XCTAssertEqual(ids(f), ["F(b,a,c)"])
    }

    func testMoveRenameCollapseAndRemoveFolder() {
        var (f, F, G) = sample()
        f.moveFolder(F, at: 3)
        XCTAssertEqual(ids(f), ["G(d)", "a", "F(b,c)"])
        f.rename(G, to: "  이름  ")
        f.rename(G, to: "   ")
        XCTAssertEqual(f.folder(G)?.name, "이름")
        f.setAllCollapsed(true)
        XCTAssertTrue(f.folders.allSatisfy(\.collapsed))
        f.removeFolder(F)
        XCTAssertEqual(ids(f), ["이름(d)", "a", "b", "c"], "papers stay when their folder is removed")
    }

    func testFileRoundTripAndUnreadableFileIsKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("paperlens-folders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (f, _, _) = sample()
        try f.save(to: dir)
        XCTAssertEqual(LibraryFolders.load(from: dir), f)
        try Data("not json".utf8).write(to: dir.appendingPathComponent(LibraryFolders.fileName))
        XCTAssertTrue(LibraryFolders.load(from: dir).items.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("folders.unreadable-") }, "\(names)")
    }
}
