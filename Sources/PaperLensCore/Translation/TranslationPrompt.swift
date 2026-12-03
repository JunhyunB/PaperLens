import Foundation

public enum TranslationPrompt {
    /// Bump when the instructions change in a way that makes old translations wrong; cached translations
    /// with another version are redone. (Rules 5 and 6 were clarified on 2026-11-11 without a bump.)
    public static let version = "v2-2"

    public static let outputSchemaJSON = """
    {"type":"object","additionalProperties":false,"required":["paragraphs"],"properties":{"paragraphs":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["id","sentences"],"properties":{"id":{"type":"string"},"sentences":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["src","ko"],"properties":{"src":{"type":"array","items":{"type":"string"}},"ko":{"type":"string"}}}}}}}}}
    """

    /// Instructions only (used as the system prompt for Claude, prepended to the input for Codex).
    public static func instructions(paperTitle: String) -> String {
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

    /// The INPUT block.
    public static func input(_ request: TranslationRequest) -> String {
        "INPUT\n" + inputJSON(request.paragraphs)
    }

    /// Single combined prompt (instructions + input).
    public static func build(_ request: TranslationRequest) -> String {
        instructions(paperTitle: request.paperTitle) + "\n\n" + input(request)
    }

    static func inputJSON(_ paragraphs: [Paragraph]) -> String {
        let payload: [[String: Any]] = paragraphs.map { p in
            ["id": p.id, "sentences": p.sentences.map { ["id": $0.id, "text": $0.text] }]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["paragraphs": payload], options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
