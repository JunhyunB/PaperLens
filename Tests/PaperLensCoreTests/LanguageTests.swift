import XCTest
@testable import PaperLensCore

/// The app's own words: every English text in the source has its Korean, and no Korean is left in the source.
final class LanguageTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private struct Source { let name: String; let text: String }

    private static let sources: [Source] = {
        let base = root.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return files.filter { ["swift", "js", "html"].contains($0.pathExtension) && !$0.path.contains("/katex/") && !$0.path.contains("/marked/") }
            .compactMap { url in (try? String(contentsOf: url, encoding: .utf8)).map { Source(name: url.lastPathComponent, text: $0) } }
    }()

    /// One string literal of a Swift source: its text the way `Phrase` makes the key, and what stands in front of it.
    private struct Literal { let key: String; let raw: String; let isPhrase: Bool }

    private static func literals(_ text: String) -> [Literal] {
        let c = Array(text)
        var out: [Literal] = []
        func starts(_ i: Int, _ s: String) -> Bool { let a = Array(s); return i + a.count <= c.count && Array(c[i..<i + a.count]) == a }

        /// Reads a literal that starts at `i` (a quote) and returns where it ends.
        func read(_ i: Int) -> Int {
            let block = starts(i, "\"\"\"")
            var j = i + (block ? 3 : 1), raw = "", n = 0
            var before = i - 1
            while before >= 0, c[before].isWhitespace { before -= 1 }
            let phrase = before >= 1 && c[before] == "(" && c[before - 1] == "L" && (before < 2 || !(c[before - 2].isLetter || c[before - 2].isNumber || c[before - 2] == "_"))
            while j < c.count {
                if block ? starts(j, "\"\"\"") : c[j] == "\"" { break }
                if c[j] == "\\", j + 1 < c.count, c[j + 1] == "(" {
                    var depth = 1, k = j + 2
                    var parts = [""]
                    while k < c.count, depth > 0 {
                        if c[k] == "\"" { let end = read(k); parts[parts.count - 1] += String(c[k..<end]); k = end; continue }
                        if c[k] == "(" || c[k] == "[" || c[k] == "{" { depth += 1 }
                        if c[k] == ")" || c[k] == "]" || c[k] == "}" { depth -= 1; if depth == 0 { break } }
                        if c[k] == ",", depth == 1 { parts.append("") } else { parts[parts.count - 1].append(c[k]) }
                        k += 1
                    }
                    n += 1
                    raw += "%\(n)"
                    if parts.count > 1 { raw += "{" + parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"")) + "}" }
                    j = k + 1
                } else if c[j] == "\\", j + 1 < c.count {
                    switch c[j + 1] { case "n": raw += "\n"; case "t": raw += "\t"; default: raw.append(c[j + 1]) }
                    j += 2
                } else { raw.append(c[j]); j += 1 }
            }
            if block {
                // The indentation of the closing quotes belongs to the source, not to the text.
                var lines = raw.components(separatedBy: "\n")
                let indent = lines.removeLast().count
                lines.removeFirst()
                raw = lines.map { String($0.dropFirst(min(indent, $0.prefix { $0 == " " }.count))) }.joined(separator: "\n")
            }
            out.append(Literal(key: raw, raw: raw, isPhrase: phrase))
            return j + (block ? 3 : 1)
        }

        var i = 0
        while i < c.count {
            if starts(i, "//") { while i < c.count, c[i] != "\n" { i += 1 } }
            else if starts(i, "/*") { i += 2; while i < c.count, !starts(i, "*/") { i += 1 }; i += 2 }
            else if starts(i, "#\"") { i += 2; while i < c.count, !starts(i, "\"#") { i += 1 }; i += 2 }
            else if c[i] == "\"" { i = read(i) }
            else { i += 1 }
        }
        return out
    }

    private static var swiftKeys: [String: String] {
        var out: [String: String] = [:]
        for s in sources where s.name.hasSuffix(".swift") { for l in literals(s.text) where l.isPhrase { out[l.key] = s.name } }
        return out
    }

    /// `T('...')` in the page scripts and `data-t="..."` and its kind in viewer.html.
    private static var pageKeys: Set<String> {
        var out: Set<String> = []
        for s in sources where !s.name.hasSuffix(".swift") {
            for pattern in [#"\bT\('((?:[^'\\]|\\.)*)'"#, #"\bT\("((?:[^"\\]|\\.)*)""#, #"data-[tw]="([^"]*)""#] {
                let re = try! NSRegularExpression(pattern: pattern)
                let text = s.text as NSString
                for m in re.matches(in: s.text, range: NSRange(location: 0, length: text.length)) { out.insert(text.substring(with: m.range(at: 1)).replacingOccurrences(of: "\\'", with: "'")) }
            }
        }
        return out
    }

    func testEveryTextHasKorean() {
        let keys = Self.swiftKeys
        XCTAssertGreaterThan(keys.count, 300)
        let missing = keys.filter { UILanguage.korean[$0.key] == nil }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        XCTAssert(missing.isEmpty, "no Korean for:\n" + missing.map { "\($0.value): \($0.key)" }.joined(separator: "\n"))
        let pages = UILanguage.pageKeys.filter { UILanguage.korean[$0] == nil }
        XCTAssert(pages.isEmpty, "no Korean for page words:\n" + pages.joined(separator: "\n"))
    }

    func testNoKoreanWithoutAText() {
        let used = Set(Self.swiftKeys.keys).union(UILanguage.pageKeys)
        let unused = UILanguage.korean.keys.filter { !used.contains($0) }.sorted()
        XCTAssert(unused.isEmpty, "not used any more:\n" + unused.joined(separator: "\n"))
    }

    func testPagesOnlyUseWordsTheyAreGiven() {
        let used = Self.pageKeys
        XCTAssertGreaterThan(used.count, 30)
        XCTAssertEqual(used.subtracting(UILanguage.pageKeys), [])
        XCTAssertEqual(Set(UILanguage.pageKeys).subtracting(used), [])
    }

    func testKoreanKeepsTheValues() {
        func marks(_ s: String) -> Set<String> {
            let re = try! NSRegularExpression(pattern: "%[1-9]")
            return Set(re.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)).map { (s as NSString).substring(with: $0.range) })
        }
        for (key, korean) in UILanguage.korean { XCTAssertEqual(marks(key), marks(korean), key) }
    }

    /// Korean belongs in Korean.swift. The rest are names people know in Korean, instructions to a model,
    /// the vault's own words, the Korean of the summary videos, and tools only the developer sees.
    func testNoKoreanInTheSource() {
        let allowed: Set<String> = ["Korean.swift", "UILanguage.swift", "TargetLanguage.swift", "TranslationPrompt.swift", "AskPrompt.swift", "MathRestorer.swift",
                                    "VaultExporter.swift", "PaperSearch.swift", "PaperFigures.swift", "SettingsView.swift", "AppSettings.swift", "DebugHooks.swift", "CLI.swift",
                                    "StoryboardPrompt.swift", "Storyboard.swift", "FilmKorean.swift"]
        var left: [String] = []
        for s in Self.sources where s.name.hasSuffix(".swift") && !allowed.contains(s.name) {
            for l in Self.literals(s.text) where l.raw.unicodeScalars.contains(where: { (0xAC00...0xD7A3).contains($0.value) }) { left.append("\(s.name): \(l.raw)") }
        }
        XCTAssert(left.isEmpty, left.joined(separator: "\n"))
    }

    func testPhrases() {
        let n = 3, one = 1, name = "50% of A"
        XCTAssertEqual(Phrase("\(n, "paragraph") left").text(in: .en), "3 paragraphs left")
        XCTAssertEqual(Phrase("\(one, "paragraph") left").text(in: .en), "1 paragraph left")
        XCTAssertEqual(Phrase("\(n, "batch", "batches")").text(in: .en), "3 batches")
        XCTAssertEqual(Phrase("Couldn't save \(name)").key, "Couldn't save %1")
        XCTAssertEqual(Phrase("Note \(name)!").text(in: .en), "Note 50% of A!")
    }

    func testTargetLanguages() {
        XCTAssertEqual(TargetLanguage.preferred(["en-US", "ja-JP", "ko-KR"]), .ja)
        XCTAssertEqual(TargetLanguage.preferred(["en-US"]), .ko)
        XCTAssertEqual(TargetLanguage(tag: "zh-Hant-TW"), .zhHant)
        XCTAssertEqual(TargetLanguage(tag: "zh-TW"), .zhHant)
        XCTAssertEqual(TargetLanguage(tag: "zh-CN"), .zhHans)
        XCTAssertNil(TargetLanguage(tag: "ar"))
        XCTAssertEqual(Translation(targetLanguage: "ko").language, .ko)
        XCTAssertEqual(Translation(targetLanguage: "xx").language, .ko)
    }

    func testSettingsOfAnOlderVersion() {
        // Somebody who used the app before there was a choice: everything stays as it was.
        let vault = SettingsUpgrade.fill(["vaultPath": "/v", "claudeModel": "opus"])
        XCTAssertEqual(vault["uiLanguage"] as? String, "ko")
        XCTAssertEqual(vault["targetLanguage"] as? String, "ko")
        XCTAssertEqual(vault["keepFiles"] as? String, "obsidian")
        XCTAssertEqual(vault["setupDone"] as? Bool, true)
        XCTAssertEqual(SettingsUpgrade.fill(["vaultPath": "", "setupDone": true])["keepFiles"] as? String, "app")
        // Never got past the first screen: starts like a new user.
        XCTAssertNil(SettingsUpgrade.fill(["vaultPath": "/v", "setupDone": false])["uiLanguage"])
        // A choice that was made is kept.
        let made = SettingsUpgrade.fill(["vaultPath": "/v", "setupDone": true, "uiLanguage": "en", "targetLanguage": "ja", "keepFiles": "folder"])
        XCTAssertEqual(made["uiLanguage"] as? String, "en")
        XCTAssertEqual(made["targetLanguage"] as? String, "ja")
        XCTAssertEqual(made["keepFiles"] as? String, "folder")
    }
}
