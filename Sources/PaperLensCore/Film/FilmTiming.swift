import Foundation

/// When everything in a summary video happens, in seconds. The voice sets the pace: every line stays as long as it takes to say it.
public struct FilmTiming: Codable, Hashable, Sendable {
    public struct Beat: Codable, Hashable, Sendable {
        public var start: Double
        public var end: Double
        /// When the voice begins the line.
        public var voice: Double
    }
    public struct Scene: Codable, Hashable, Sendable {
        public var start: Double
        public var end: Double
        public var beats: [Beat]
    }

    public var scenes: [Scene] = []
    public var duration = 0.0

    /// `seconds`: how long each spoken line is, in the order of `Storyboard.spoken`.
    public init(_ board: Storyboard, seconds: [Double]) {
        var t = 0.0, line = 0
        for (i, scene) in board.scenes.enumerated() {
            let start = t
            var beats: [Beat] = []
            // The first picture gets a moment to arrive before anyone speaks.
            t += i == 0 ? 0.5 : 0.1
            for b in scene.beats.indices {
                let length = seconds.indices.contains(line) ? seconds[line] : 0
                line += 1
                let voice = t + 0.15, last = b == scene.beats.count - 1
                let end = voice + length + (last ? 0.62 : 0.34)
                beats.append(Beat(start: t, end: end, voice: voice))
                t = end
            }
            if i == board.scenes.count - 1 { t += 1.6; beats[beats.count - 1].end = t }
            scenes.append(Scene(start: start, end: t, beats: beats))
        }
        duration = t
    }

    /// When each spoken line begins.
    public var voices: [Double] { scenes.flatMap { $0.beats.map(\.voice) } }
}
