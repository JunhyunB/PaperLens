import Foundation

/// Tables between rules, with "Table 1" right above or below them. Their cells stay as they are: "Method" and "Training time" would be
/// translated and the other cells not, in letters that are too small for them. Only running text in a table is translated, like a prompt
/// or an answer.
enum LayoutTables {
    private static let title = try! NSRegularExpression(pattern: "^(Table|Tab\\.)\\s*[A-Z]?[\\d.]*\\d", options: [.caseInsensitive])
    /// "3.3 Results", but not "0.4 M". With one of them between the rules, these are not the rules of one table.
    private static let section = try! NSRegularExpression(pattern: "^(\\d+(\\.\\d+)+|[A-Z](\\.\\d+)+)\\.?\\s+[A-Z][A-Za-z]{2}")

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool { pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }

    /// Marks the blocks of a page that are cells. Returns the ids of those that hold a paragraph.
    @discardableResult static func mark(_ blocks: inout [LayoutBlock], on page: () -> TranslatedPDFRenderer.PageInk?) -> Set<String> {
        var texts: Set<String> = []
        let titles = blocks.filter { matches(title, $0.text) }.map(\.rect)
        guard !titles.isEmpty, let rules = page().map(LayoutAlgorithms.rules) else { return texts }
        // Rules of one table are as wide as each other.
        var groups: [[CGRect]] = []
        for rule in rules.sorted(by: { $0.midY > $1.midY }) {
            if let i = groups.firstIndex(where: { abs($0[0].minX - rule.minX) < 4 && abs($0[0].maxX - rule.maxX) < 4 }) { groups[i].append(rule) } else { groups.append([rule]) }
        }
        for title in titles {
            var nearest: (distance: CGFloat, table: CGRect)?
            for group in groups where min(group[0].maxX, title.maxX) - max(group[0].minX, title.minX) > 0.3 * min(group[0].width, title.width) {
                // Up to the next title on either side.
                let others = titles.filter { $0 != title && min($0.maxX, title.maxX) - max($0.minX, title.minX) > 10 }
                let end = others.filter { $0.midY < title.midY }.map(\.maxY).max() ?? -.infinity, start = others.filter { $0.midY > title.midY }.map(\.minY).min() ?? .infinity
                let below = group.filter { $0.maxY < title.minY + 2 && $0.midY > end }, above = group.filter { $0.minY > title.maxY - 2 && $0.midY < start }
                for (part, distance) in [(below, title.minY - (below.first?.maxY ?? 0)), (above, (above.last?.minY ?? .infinity) - title.maxY)] where part.count > 1 && distance < 40 && distance < nearest?.distance ?? .infinity {
                    nearest = (distance, part[0].union(part[part.count - 1]))
                }
            }
            guard let table = nearest?.table, table.height > 15 else { continue }
            let inside = blocks.indices.filter { table.insetBy(dx: -3, dy: 0).contains(CGPoint(x: blocks[$0].rect.midX, y: blocks[$0].rect.midY)) }
            guard !inside.contains(where: { matches(section, blocks[$0].text) }) else { continue }
            for i in inside where blocks[i].translate {
                if isText(blocks[i]) { if isWrapped(blocks[i]) { texts.insert(blocks[i].id) }; continue }
                blocks[i].role = .table
                blocks[i].translate = false
            }
        }
        return texts
    }

    /// A few lines of running text, and no column that says the same in every row. When it begins in the middle of a sentence, its first
    /// line went to the row of the table.
    private static func isText(_ block: LayoutBlock) -> Bool {
        LayoutExtractor.proseWords(Set(block.text.split(separator: " ")).joined(separator: " ")) >= 12 && !LayoutExtractor.startsLowercase(block.text)
    }

    /// A paragraph in one cell fills every line but its last. The names of several rows in one block do not, or begin like "L31/N1290" and "+the word".
    private static func isWrapped(_ block: LayoutBlock) -> Bool {
        let rows = LayoutExtractor.rows(of: block.lines.map(\.rect)).sorted { $0.midY > $1.midY }
        return rows.dropLast().allSatisfy { $0.maxX > block.rect.minX + 0.97 * block.rect.width }
            && block.text.first.map { $0.isLetter || "“\"‘'(".contains($0) } == true && !block.text.prefix { $0 != " " }.contains(where: \.isNumber)
    }
}
