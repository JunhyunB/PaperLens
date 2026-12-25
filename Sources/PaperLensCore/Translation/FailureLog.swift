import Foundation

/// Every failed call and every wait, one line each (`failures.log` in the library folder). A paragraph
/// forgets its reason once a later try succeeds; this file still tells what happened last night.
public struct FailureLog: Sendable {
    public static let fileName = "failures.log"
    public let url: URL
    private let maxBytes: Int

    public init(directory: URL, maxBytes: Int = 512 * 1024) {
        url = directory.appendingPathComponent(Self.fileName)
        self.maxBytes = maxBytes
    }

    public func add(_ parts: String..., at date: Date = Date()) {
        let time = date.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                                            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let line = ([time] + parts).map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }.joined(separator: "  |  ") + "\n"
        var data = (try? Data(contentsOf: url)) ?? Data()
        data.append(Data(line.utf8))
        if data.count > maxBytes {
            // Keep the newer half, from the start of a line.
            let half = data.suffix(maxBytes / 2)
            data = half.firstIndex(of: 0x0A).map { Data(half[half.index(after: $0)...]) } ?? Data(half)
        }
        try? data.write(to: url, options: .atomic)
    }
}
