import Foundation

/// The language of the app's own words: menus, buttons, messages. Not the language papers are translated into
/// (that is `TargetLanguage`). The source has every text in English; another language is a table from that English.
public enum UILanguage: String, CaseIterable, Codable, Sendable {
    case en, ko

    /// The language in its own words.
    public var name: String {
        switch self {
        case .en: return "English"
        case .ko: return "한국어"
        }
    }

    var table: [String: String] {
        switch self {
        case .en: return [:]
        case .ko: return Self.korean
        }
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var chosen = UILanguage.en

    /// What `L` answers in, for the whole process.
    public static var current: UILanguage {
        get { lock.withLock { chosen } }
        set { lock.withLock { chosen = newValue } }
    }

    /// For dates and numbers in the app's own words.
    public var locale: Locale { Locale(identifier: self == .ko ? "ko_KR" : "en_US") }

    /// The words the pages (reader.js, chat.js, viewer.js, webpage.js) show, by their English. Empty for English.
    public static var pageWords: [String: String] {
        let table = current.table
        return table.isEmpty ? [:] : Dictionary(uniqueKeysWithValues: Self.pageKeys.map { ($0, table[$0] ?? $0) })
    }

    /// A script that hands a page its words. Goes in before the page's own scripts.
    public static var pageScript: String {
        let data = (try? JSONSerialization.data(withJSONObject: pageWords, options: [.sortedKeys])) ?? Data("{}".utf8)
        return "window.PL_WORDS = \(String(decoding: data, as: UTF8.self));"
    }
}

/// A text of the app in the current language. Write it in English: `L("Add paper")`, `L("Saved \(name)")`.
/// A number with its noun: `L("\(n, "paragraph") left")` is "1 paragraph left" or "3 paragraphs left".
/// Every text needs an entry in the tables (Korean.swift); `LanguageTests` looks for missing ones.
public func L(_ phrase: Phrase) -> String { phrase.text(in: .current) }

/// The English text with its values taken out: "Saved %1", with ["paper.pdf"].
public struct Phrase: ExpressibleByStringInterpolation, Sendable {
    public struct Value: Sendable {
        var text: String
        /// "paragraph" or "paragraphs", for English only.
        var noun: String?
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var values: [Value] = []

        public init(literalCapacity: Int, interpolationCount: Int) { key.reserveCapacity(literalCapacity + interpolationCount * 2) }

        public mutating func appendLiteral(_ literal: String) { key += literal }

        public mutating func appendInterpolation<T>(_ value: T) {
            values.append(Value(text: "\(value)"))
            key += "%\(values.count)"
        }

        /// A count and what is counted. The plural is the noun with an "s" unless it is given.
        public mutating func appendInterpolation(_ count: Int, _ one: String, _ many: String? = nil) {
            values.append(Value(text: "\(count)", noun: count == 1 ? one : many ?? one + "s"))
            key += "%\(values.count){\(one)}"
        }
    }

    public let key: String
    let values: [Value]

    public init(stringLiteral value: String) { key = value; values = [] }
    public init(stringInterpolation i: StringInterpolation) { key = i.key; values = i.values }

    func text(in language: UILanguage) -> String {
        let form = language.table[key] ?? key
        guard !values.isEmpty else { return form }
        var out = "", rest = Substring(form)
        while let mark = rest.firstIndex(of: "%") {
            out += rest[..<mark]
            rest = rest[rest.index(after: mark)...]
            guard let digit = rest.first?.wholeNumberValue, values.indices.contains(digit - 1) else { out += "%"; continue }
            rest = rest.dropFirst()
            let value = values[digit - 1]
            out += value.text
            // "%1{paragraph}" stands for the number and its noun.
            if value.noun != nil, rest.first == "{", let end = rest.firstIndex(of: "}") {
                out += " " + (value.noun ?? "")
                rest = rest[rest.index(after: end)...]
            }
        }
        return out + rest
    }
}

extension UILanguage {
    /// Every text of the page scripts (`T('...')` in reader.js, chat.js, viewer.js, webpage.js and viewer.html).
    static let pageKeys = [
        // reader.js, webpage.js
        "Translating", "Failed", "Try again", "Requested", "Read up to here", "Click to remove", "Note", "Ask", "Follow up", "New question",
        "Downloading the figures...", "Download again", "Couldn't download the figures. ", "View figure %1 larger",
        // chat.js
        "Figure: %1", "About the whole paper", "Show this place in the text", "The page changed and this sentence could not be found",
        "Sign in", "Saved to notes", "Save as note",
        // viewer.js, viewer.html
        "Hide original", "Show original", "Figure", "%1 of %2", "figure %1 of %2", "%1 figures in all", "Couldn't open the figure file",
        "Copied", "Copy", "Getting the figure...", "Previous figure", "Next figure", "Zoom out", "Actual size", "Zoom in", "Fit to window",
        "Copy the figure", "Save", "Save to a file", "Open in its own window", "Own window", "Close",
    ]
}
