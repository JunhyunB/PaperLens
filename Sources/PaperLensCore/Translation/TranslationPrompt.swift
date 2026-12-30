import Foundation

public enum TranslationPrompt {
    /// Bump when the instructions change in a way that makes old translations wrong; cached translations
    /// with another version are redone. (Rules 5 and 6 were clarified on 2026-11-11 without a bump.)
    public static let version = "v2-2"

    public static let outputSchemaJSON = """
    {"type":"object","additionalProperties":false,"required":["paragraphs"],"properties":{"paragraphs":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["id","sentences"],"properties":{"id":{"type":"string"},"sentences":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["src","ko"],"properties":{"src":{"type":"array","items":{"type":"string"}},"ko":{"type":"string"}}}}}}}}}
    """

    /// Which instructions a translation was made with. Korean keeps the plain number, so translations from
    /// before there were other languages stay valid.
    public static func version(for language: TargetLanguage) -> String {
        language == .ko ? version : "\(version)-\(language.rawValue)"
    }

    /// The shape of the answer. "ko" is the field of the first language; another one is asked for as "text", so
    /// that the name does not suggest Korean.
    static func outputSchema(for language: TargetLanguage) -> String {
        language == .ko ? outputSchemaJSON : outputSchemaJSON.replacingOccurrences(of: "\"ko\"", with: "\"text\"")
    }

    /// Instructions only (used as the system prompt for Claude, prepended to the input for Codex).
    public static func instructions(paperTitle: String, language: TargetLanguage = .ko) -> String {
        language == .ko ? korean(paperTitle: paperTitle) : other(paperTitle: paperTitle, language: language)
    }

    private static func korean(paperTitle: String) -> String {
        """
        You are translating an academic paper from English into Korean for a machine learning researcher. \
        Paper title: "\(paperTitle)".

        INPUT is a JSON object {"paragraphs":[{"id":"p3","sentences":[{"id":"p3-s1","text":"..."}]}]}.
        OUTPUT must be ONLY a JSON object with this exact shape and nothing else (no prose, no code fences):
        {"paragraphs":[{"id":"p3","sentences":[{"src":["p3-s1"],"ko":"번역 문장"}]}]}

        Rules
        1. Translate every paragraph and keep each paragraph "id" unchanged.
        2. Each output sentence lists in "src" the ids of the source sentences it translates. Every source sentence id of a paragraph must appear exactly once across that paragraph's output. Prefer one output sentence per source sentence; merge two sources into one Korean sentence, or split one source into two, only when the Korean clearly reads better. Keep the original order.
        3. Register: 학술 문어체 ("~한다", "~이다"), precise and faithful. No commentary, no omissions, no additions, no softening.
        4. Technical terms: write the English term first, then a Korean gloss in parentheses, the first time the term appears in a paragraph, e.g. "attention(어텐션)", "fine-tuning(미세조정)", "encoder(인코더)". Never the reverse order ("어텐션(attention)" is wrong). After the first mention use the English term alone. Model names, dataset names, benchmark names, proper nouns, citations such as [12] or (Smith et al., 2020), numbers, units, URLs and code stay exactly as written.
        5. Tokens like ⟦m12⟧ are placeholders for inline math or inline markup (a link or emphasis starts at one token and ends at the next). Copy each one verbatim (same id, same ⟦ ⟧ brackets, no spaces inside) into the Korean sentence at the matching position. Never drop, alter, duplicate or reorder them. Text between two placeholders is ordinary text: translate it.
        6. Very short paragraphs are headings, captions or labels: translate them into Korean too (never return the English unchanged, except for names and identifiers), do not add a trailing period, keep "Figure 1"/"Table 2" labels in English.
        7. Do not translate text that is code, a file path or a URL.
        """
    }

    /// The same rules as for Korean, except how the language writes and what it does with technical terms.
    private static func other(paperTitle: String, language: TargetLanguage) -> String {
        let name = language.englishName, style = Style.of(language)
        return """
        You are translating an academic paper from English into \(name) for a researcher who reads \(name). \
        Paper title: "\(paperTitle)".

        INPUT is a JSON object {"paragraphs":[{"id":"p3","sentences":[{"id":"p3-s1","text":"..."}]}]}.
        OUTPUT must be ONLY a JSON object with this exact shape and nothing else (no prose, no code fences):
        {"paragraphs":[{"id":"p3","sentences":[{"src":["p3-s1"],"text":"\(style.example)"}]}]}

        Rules
        1. Translate every paragraph and keep each paragraph "id" unchanged. Every "text" is written in \(name).
        2. Each output sentence lists in "src" the ids of the source sentences it translates. Every source sentence id of a paragraph must appear exactly once across that paragraph's output. Prefer one output sentence per source sentence; merge two sources into one \(name) sentence, or split one source into two, only when the \(name) clearly reads better. Keep the original order.
        3. Register: \(style.register) Precise and faithful. No commentary, no omissions, no additions, no softening.
        4. Technical terms: \(style.terms) Model names, dataset names, benchmark names, proper nouns, citations such as [12] or (Smith et al., 2020), numbers, units, URLs and code stay exactly as written.
        5. Tokens like ⟦m12⟧ are placeholders for inline math or inline markup (a link or emphasis starts at one token and ends at the next). Copy each one verbatim (same id, same ⟦ ⟧ brackets, no spaces inside) into the \(name) sentence at the matching position. Never drop, alter or duplicate them. Text between two placeholders is ordinary text: translate it.
        6. Very short paragraphs are headings, captions or labels: translate them into \(name) too (never return the English unchanged, except for names and identifiers), do not add a final period, keep "Figure 1"/"Table 2" labels in English.
        7. Do not translate text that is code, a file path or a URL.
        """
    }

    /// What differs from language to language.
    private struct Style {
        var example: String, register: String, terms: String

        /// The English term stays, with its meaning in brackets once.
        private static func glossed(_ example: String) -> String {
            "write the English term first, then its translation in parentheses, the first time the term appears in a paragraph, e.g. \(example). After the first mention use the English term alone. A word that has long had an everyday equivalent in the field (data, model, learning, experiment, result) is simply translated."
        }
        /// The translated term is used, with the English one in brackets once.
        private static func translated(_ example: String) -> String {
            "use the term that researchers in the field use in this language. The first time such a term appears in a paragraph, add the English term in parentheses when a reader might want to look it up, e.g. \(example). Terms that the field uses in English in this language too (prompt, token, benchmark, embedding, fine-tuning, transformer) stay in English."
        }

        static func of(_ language: TargetLanguage) -> Style {
            switch language {
            case .ko: return Style(example: "", register: "", terms: "")
            case .ja: return Style(example: "翻訳文。", register: "学術論文の「である」調, with the punctuation 、 and 。.",
                                   terms: glossed("\"attention(注意機構)\", \"fine-tuning(微調整)\", \"encoder(エンコーダ)\""))
            case .zhHans: return Style(example: "译文。", register: "学术书面语 in Simplified Chinese as written in mainland China, with full-width Chinese punctuation: in the Chinese text write ， 。 ： ；, never the ASCII , . : ;, also right after an English term or a closing parenthesis.",
                                       terms: glossed("\"attention(注意力)\", \"fine-tuning(微调)\", \"encoder(编码器)\""))
            case .zhHant: return Style(example: "譯文。", register: "學術書面語 in Traditional Chinese with the vocabulary used in Taiwan (資訊, 網路, 程式), with full-width Chinese punctuation: in the Chinese text write ， 。 ： ；, never the ASCII , . : ;, also right after an English term or a closing parenthesis.",
                                       terms: glossed("\"attention(注意力)\", \"fine-tuning(微調)\", \"encoder(編碼器)\""))
            case .es: return Style(example: "Frase traducida.", register: "formal academic Spanish that is neutral across countries, impersonal or first person plural as in the original, with opening ¿ and ¡.",
                                   terms: translated("\"atención (attention)\", \"codificador (encoder)\""))
            case .fr: return Style(example: "Phrase traduite.", register: "formal academic French (« nous » where the original says \"we\"), with French quotation marks « » and French spacing before : ; ? !.",
                                   terms: translated("\"attention\" needs none, \"encodeur (encoder)\", \"élagage (pruning)\""))
            case .de: return Style(example: "Übersetzter Satz.", register: "formal academic German (\"wir\" where the original says \"we\"), with German quotation marks „ “ and correct compounds.",
                                   terms: translated("\"Aufmerksamkeit (attention)\", \"Kodierer (encoder)\""))
            }
        }
    }

    /// The INPUT block.
    public static func input(_ request: TranslationRequest) -> String {
        "INPUT\n" + inputJSON(request.paragraphs)
    }

    /// Single combined prompt (instructions + input).
    public static func build(_ request: TranslationRequest) -> String {
        instructions(paperTitle: request.paperTitle, language: request.language) + "\n\n" + input(request)
    }

    static func inputJSON(_ paragraphs: [Paragraph]) -> String {
        let payload: [[String: Any]] = paragraphs.map { p in
            ["id": p.id, "sentences": p.sentences.map { ["id": $0.id, "text": $0.text] }]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["paragraphs": payload], options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
