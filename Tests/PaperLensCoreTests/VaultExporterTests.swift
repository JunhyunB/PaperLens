import XCTest
@testable import PaperLensCore

final class VaultExporterTests: XCTestCase {
    /// Folder names chosen in the setup sheet are used, missing folders are created, and an empty
    /// template path falls back to the built-in note template.
    func testCustomFoldersAndDefaultTemplate() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("paperlens-vault-\(UUID().uuidString)", isDirectory: true)
        let paperDir = base.appendingPathComponent("paper"), vault = base.appendingPathComponent("vault")
        try fm.createDirectory(at: paperDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: vault, withIntermediateDirectories: true)
        let extract = try JSONSerialization.data(withJSONObject: ["url": "https://example.com/a", "title": "A page",
                                                                  "units": [["key": "Alpha beta gamma.", "tag": "P"]]])
        let (doc, _) = try WebPageImporter.build(extractJSON: String(decoding: extract, as: UTF8.self),
                                                 url: URL(string: "https://example.com/a")!, directory: paperDir)
        try doc.save(to: paperDir)

        var config = VaultConfig(vaultRoot: vault)
        config.inboxDirectory = "Inbox/Papers"
        config.translationsDirectory = "번역"
        config.templatePath = ""
        let result = try VaultExporter.export(document: doc, paperDirectory: paperDir, config: config)
        XCTAssertTrue(result.noteURL.path.hasPrefix(vault.appendingPathComponent("Inbox/Papers").path))
        XCTAssertTrue(result.markdownURL.path.hasPrefix(vault.appendingPathComponent("번역").path))
        let note = try String(contentsOf: result.noteURL, encoding: .utf8)
        XCTAssertTrue(note.hasPrefix("---"))
        XCTAssertTrue(note.contains("[[번역/\(result.slug)/번역.md]]"))
        XCTAssertFalse(fm.fileExists(atPath: vault.appendingPathComponent("10_INBOX").path))
    }
}
