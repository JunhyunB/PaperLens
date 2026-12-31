import Foundation

/// Algorithm boxes: "Algorithm 1 Training" between two rules, its steps, and a third rule. The title is translated like a caption. The
/// steps stay as they are, like equations and tables: as running text they would lose their lines.
enum LayoutAlgorithms {
    /// With the number of the box on its page: two can stand side by side.
    enum Part: Equatable {
        case title(Int), step(Int)
        var isTitle: Bool { if case .title = self { return true } else { return false } }
    }

    private static let title = try! NSRegularExpression(pattern: "^(Algorithm|Alg\\.|Procedure|Protocol|Pseudocode|Program|Listing)\\s*([A-Z]\\.?)?\\d", options: [.caseInsensitive])

    /// Marks the lines of a page that belong to one. A line of the text can begin with "Algorithm 1" as well ("Algorithm 1 shows ..."),
    /// but only a title has a rule right above it, and two more of the same width below.
    static func mark(_ lines: inout [LayoutExtractor.RawLine], on page: () -> TranslatedPDFRenderer.PageInk?) {
        let titles = lines.indices.filter { !lines[$0].vertical && title.firstMatch(in: lines[$0].text, range: NSRange(lines[$0].text.startIndex..., in: lines[$0].text)) != nil }
        guard !titles.isEmpty, let rules = page().map(rules) else { return }
        for i in titles {
            let r = lines[i].rect
            guard let top = rules.filter({ $0.minY > r.midY && $0.minY - r.maxY < 8 && abs($0.minX - r.minX) < 8 }).min(by: { $0.minY < $1.minY }) else { continue }
            let below = rules.filter { $0.minY < r.midY && abs($0.minX - top.minX) < 4 && abs($0.maxX - top.maxX) < 4 }.sorted { $0.minY > $1.minY }
            guard below.count >= 2 else { continue }
            // The title has all the room between its two rules: the translation can be longer, and it must not cover them.
            let room = CGRect(x: top.minX, y: below[0].maxY + 1.7, width: top.width, height: top.minY - below[0].maxY - 3.4)
            for k in lines.indices {
                let q = lines[k].rect
                // The numbers of the steps can stand left of the rules.
                guard q.midY < top.minY, q.midY > below[1].maxY, min(q.maxX, top.maxX) - max(q.minX, top.minX - 14) > 0.5 * min(q.width, top.width) else { continue }
                lines[k].part = q.midY > below[0].minY ? .title(i) : .step(i)
                if q.midY > below[0].minY { lines[k].rect = room }
            }
        }
    }

    /// Thin horizontal lines, longer than a quarter of a column.
    private static func rules(on page: TranslatedPDFRenderer.PageInk) -> [CGRect] {
        let scale = TranslatedPDFRenderer.PageInk.scale, w = page.width, step = Int(20 * scale), shortest = Int(60 * scale)
        var found: [(from: Int, to: Int, first: Int, last: Int)] = []
        for y in 0..<page.height {
            func isDark(_ x: Int) -> Bool { page.grey[y * w + x] < 190 }
            var x = 0
            while x < w {
                guard isDark(x) else { x += step; continue }
                var a = x, b = x
                while a > 0, isDark(a - 1) { a -= 1 }
                while b + 1 < w, isDark(b + 1) { b += 1 }
                if b - a > shortest {
                    if let k = found.lastIndex(where: { $0.last == y - 1 && abs($0.from - a) < 4 && abs($0.to - b) < 4 }) { found[k].last = y } else { found.append((a, b, y, y)) }
                }
                x = b + step
            }
        }
        return found.filter { $0.last - $0.first < Int(3 * scale) }.map {
            CGRect(x: page.box.minX + CGFloat($0.from) / scale, y: page.box.minY + CGFloat(page.height - 1 - $0.last) / scale,
                   width: CGFloat($0.to - $0.from + 1) / scale, height: CGFloat($0.last - $0.first + 1) / scale)
        }
    }
}
