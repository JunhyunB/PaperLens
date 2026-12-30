import Foundation

/// The Korean the videos are made of: how numbers and letters are read aloud, and a few words on the pictures.
/// The app's own words are in `Language/`.
extension Narrator {
    /// "28.4" -> "이십팔점사", "DK" -> "디케이". Also how many syllables may hide in the words that stay as they are.
    static func readOut(_ text: String) -> (String, hidden: Double) {
        let digits = Array("영일이삼사오육칠팔구")
        let letters: [Character: String] = ["A": "에이", "B": "비", "C": "씨", "D": "디", "E": "이", "F": "에프", "G": "지", "H": "에이치", "I": "아이", "J": "제이", "K": "케이", "L": "엘", "M": "엠",
                                            "N": "엔", "O": "오", "P": "피", "Q": "큐", "R": "알", "S": "에스", "T": "티", "U": "유", "V": "브이", "W": "더블유", "X": "엑스", "Y": "와이", "Z": "제트"]
        func whole(_ n: Int) -> String {
            if n == 0 { return "영" }
            var out = "", rest = n
            for unit in ["", "만", "억", "조"] where rest > 0 {
                let four = rest % 10000
                rest /= 10000
                guard four > 0 else { continue }
                var part = ""
                for (place, name) in [(1000, "천"), (100, "백"), (10, "십"), (1, "")] {
                    let d = four / place % 10
                    if d > 0 { part += (d == 1 && place > 1 ? "" : String(digits[d])) + name }
                }
                out = part + unit + out
            }
            return out
        }
        var hidden = 0.0
        let spelled = text.replacing(#/[A-Za-z]+/#) { m in
            let word = m.output.uppercased()
            if word.count <= 3 { return word.map { letters[$0] ?? "" }.joined() }
            hidden += Double(word.count) * 0.7
            return " "
        }
        let read = spelled.replacing(#/(\d[\d,]*)(?:\.(\d+))?/#) { m in
            guard let n = Int(m.output.1.replacing(",", with: "")), n < 1_000_000_000_000 else { return String(m.output.0) }
            return whole(n) + (m.output.2.map { "점" + String($0.map { digits[Int(String($0))!] }) } ?? "")
        }
        return (read.replacing("%", with: "퍼센트").replacing("×", with: "곱하기").replacing("−", with: "마이너스"), hidden)
    }
}

enum FilmKorean {
    /// "Ashish Vaswani 외 7명"
    static func others(_ count: Int) -> String { " 외 \(count)명" }
    /// Before the name of a figure or a table: "논문의 Figure 2".
    static func of(_ source: PaperSource) -> String { source == .web ? "글의" : "논문의" }
}
