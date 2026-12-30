import Foundation

/// A voice a summary video can be read with: a model on Hugging Face and how to call it. The list is fixed and every
/// entry was tried on Korean. A free repository id is not offered: some loaders of mlx-audio unpickle files, so an
/// arbitrary repository could run code on this Mac.
public struct NarrationVoice: Identifiable, Hashable, Sendable {
    public var id: String
    /// "Qwen3-TTS 1.7B · sohee", in the app's language.
    public var title: String {
        switch id {
        case "zonos3-seoyeon": return "ZONOS3-Mini · " + L("Seoyeon")
        case "zonos3-minjun": return "ZONOS3-Mini · " + L("Minjun")
        default: return "Qwen3-TTS 1.7B · sohee"
        }
    }
    /// What it is like, for the choice.
    public var about: String {
        switch id {
        case "zonos3-seoyeon": return L("Female. Twice as fast and half the size.")
        case "zonos3-minjun": return L("Male. Twice as fast, but reads more lines again than Seoyeon.")
        default: return L("Female. The clearest pronunciation.")
        }
    }
    public var model: String
    public var revision: String
    /// Gigabytes on the first use.
    public var download: Double
    var speaker: String?
    var language: String?
    var temperature: Double?
    /// Audio tokens a second, to cut off a line that does not end by itself: after `n / syllables + slack` seconds
    /// for `n` syllables.
    var tokensPerSecond: Double?
    var syllables: Double?
    var slack: Double?
    /// The voice takes its time; a little faster is closer to how people explain things.
    var tempo = 1.0

    public static let all: [NarrationVoice] = [
        NarrationVoice(id: "qwen-1.7b-sohee",
                       model: "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-8bit", revision: "41d3337e8b7f2843a75841595fc14e4b9a7a4b96", download: 3.1,
                       speaker: "sohee", language: "korean", temperature: 0.6, tokensPerSecond: 12.5, tempo: 1.07),
        // After a short line ZONOS3 goes on with invented words unless it is cut off close to the end.
        NarrationVoice(id: "zonos3-seoyeon",
                       model: "mlx-community/ZONOS3-Mini", revision: "c3b1320037be83fdbe57586bd6678573de1789f4", download: 1.4,
                       speaker: "seoyeon", language: "ko", tokensPerSecond: 15, syllables: 3.8, slack: 0.6),
        NarrationVoice(id: "zonos3-minjun",
                       model: "mlx-community/ZONOS3-Mini", revision: "c3b1320037be83fdbe57586bd6678573de1789f4", download: 1.4,
                       speaker: "minjun", language: "ko", tokensPerSecond: 15, syllables: 3.8, slack: 0.6),
    ]
    public static let standard = all[0]
    public static func named(_ id: String) -> NarrationVoice { all.first { $0.id == id } ?? standard }
}
