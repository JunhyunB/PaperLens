import Foundation

/// A language English papers are translated into. Each paper keeps the one it was translated into
/// (`Translation.targetLanguage`); the settings only say what the next paper starts with.
public enum TargetLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case ko, ja, zhHans = "zh-Hans", zhHant = "zh-Hant", es, fr, de

    public var id: String { rawValue }

    /// The language in its own words.
    public var name: String {
        switch self {
        case .ko: return "한국어"
        case .ja: return "日本語"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .es: return "Español"
        case .fr: return "Français"
        case .de: return "Deutsch"
        }
    }

    /// For the instructions to the model.
    var englishName: String {
        switch self {
        case .ko: return "Korean"
        case .ja: return "Japanese"
        case .zhHans: return "Simplified Chinese"
        case .zhHant: return "Traditional Chinese (Taiwan)"
        case .es: return "Spanish"
        case .fr: return "French"
        case .de: return "German"
        }
    }

    /// For menus: "日本語 (Beta)".
    public var menuName: String { isBeta ? L("\(name) (Beta)") : name }

    /// Everything but Korean has only been tried on a few papers.
    public var isBeta: Bool { self != .ko }

    /// What stands between two sentences.
    public var sentenceGap: String {
        switch self {
        case .ja, .zhHans, .zhHant: return ""
        default: return " "
        }
    }

    /// Written without spaces between words: a line may break after any letter.
    public var breaksAnywhere: Bool { sentenceGap.isEmpty }

    /// The first of the Mac's languages that papers can be translated into, else Korean.
    public static func preferred(_ languages: [String] = Locale.preferredLanguages) -> TargetLanguage {
        languages.lazy.compactMap { TargetLanguage(tag: $0) }.first ?? .ko
    }

    /// From a language tag such as "ja-JP" or "zh-Hant-TW".
    public init?(tag: String) {
        let l = Locale.Language(identifier: tag)
        switch l.languageCode?.identifier {
        case "zh": self = l.script?.identifier == "Hant" || ["TW", "HK", "MO"].contains(l.region?.identifier ?? "") ? .zhHant : .zhHans
        case let code?: self.init(rawValue: code)
        case nil: return nil
        }
    }
}

extension Translation {
    /// A name this version does not know counts as Korean, the only language there was at first.
    public var language: TargetLanguage { TargetLanguage(rawValue: targetLanguage) ?? .ko }
}

extension PaperDocument {
    /// The translated sentences as one text, with what this language puts between them.
    public func joined(_ sentences: [TranslatedSentence]) -> String { sentences.map(\.ko).joined(separator: translation.language.sentenceGap) }
}
