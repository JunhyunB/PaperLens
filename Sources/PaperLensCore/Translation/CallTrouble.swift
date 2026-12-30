import Foundation

/// Reads from a failed call whether waiting would help. Give it the tool's own words about the failure only,
/// never a whole output: Codex repeats the paper text there, and a paper may talk about limits and logins.
///
/// The wordings were collected on 2026-12-25 from the real tools (Claude CLI 2.1.353, Codex CLI 0.179.0)
/// talking to a stand-in server that refused them in different ways.
public enum CallTrouble {
    /// `status` and `kind`: the HTTP status and the error name, when the tool reports them (Claude does).
    public static func error(_ text: String, status: Int? = nil, kind: String? = nil, exitCode: Int32 = 1, now: Date = Date()) -> TranslationError {
        if status == 401 || CLIAccount.looksSignedOut(text) { return .authExpired(text) }
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        if kind == "usage_limit_reached" || saysLimit(t) { return .limitReached(until: resetTime(in: text, now: now), detail: text) }
        if let status, status == 408 || status == 429 || status >= 500 { return .busy(text) }
        if kind == "connection_failed" || busyWords.contains(where: t.contains) { return .busy(text) }
        return .cliFailed(code: exitCode, detail: text)
    }

    private static func saysLimit(_ t: String) -> Bool {
        if t.contains("not your usage limit") { return false }
        return t.contains("hit your") && t.contains("limit") || t.contains("usage limit") || t.contains("spend limit")
            || t.contains("out of usage credits") || t.contains("out of extra usage") || t.contains("quota exceeded")
    }

    private static let busyWords = [
        "overloaded", "high demand", "at capacity", "temporarily", "too many requests", "rate limit", "server-side issue",
        "internal server error", "econn", "enotfound", "etimedout", "can't reach the api", "connection refused", "connection error",
        "waiting for network", "socket hang up", "fetch failed", "stream disconnected", "stopped arriving", "went to sleep",
        // The text did not reach the tool within its 3 seconds (this Mac was too busy).
        "no stdin data", "input must be provided",
    ]

    /// Which limit it is, in Korean: "5시간 한도", "주간 한도", "Opus 한도".
    public static func limitName(_ detail: String) -> String {
        let t = detail.replacingOccurrences(of: "’", with: "'")
        guard let m = t.firstMatch(of: #/hit your (.+?) limit/#.ignoresCase()) else { return L("usage limit") }
        switch m.1.lowercased() {
        case "5-hour", "session": return L("5-hour limit")
        case "weekly": return L("weekly limit")
        case "monthly spend": return L("monthly spending limit")
        case "usage": return L("usage limit")
        default: return L("\(m.1) limit")
        }
    }

    // MARK: - When the limit ends

    /// "resets 8:40am (Asia/Seoul)", "resets Dec 28 at 6pm (Asia/Seoul)" (Claude), "try again at 8:45 AM",
    /// "try again at Dec 28th, 2026 6:05 PM" (Codex). nil when no time is named.
    public static func resetTime(in text: String, now: Date = Date()) -> Date? {
        let time = #/(?:resets|try again at)\s+(?:(?<month>[A-Z][a-z]{2})[a-z]*\s+(?<day>\d{1,2})(?:st|nd|rd|th)?(?:,\s*(?<year>\d{4}))?,?\s+(?:at\s+)?)?(?<hour>\d{1,2})(?::(?<minute>\d{2}))?\s*(?<half>am|pm)(?:\s*\((?<zone>[A-Za-z_]+(?:/[A-Za-z_+\-0-9]+)*)\))?/#
            .ignoresCase()
        guard let m = text.firstMatch(of: time), let hour = Int(m.hour), (1...12).contains(hour) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = m.zone.flatMap { TimeZone(identifier: String($0)) } ?? .current
        var parts = DateComponents()
        parts.hour = hour % 12 + (m.half.lowercased() == "pm" ? 12 : 0)
        parts.minute = m.minute.flatMap { Int($0) } ?? 0

        guard let monthName = m.month, let day = m.day.flatMap({ Int($0) }) else {
            // Only a time of day: the next one. Minutes after the reset the "next" one would be tomorrow's,
            // so a time that has just gone by counts as now.
            guard let next = calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime) else { return nil }
            return next.timeIntervalSince(now) > 23 * 3600 ? now : next
        }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        guard let month = months.firstIndex(of: monthName.lowercased()) else { return nil }
        parts.month = month + 1
        parts.day = day
        parts.year = m.year.flatMap { Int($0) } ?? calendar.component(.year, from: now)
        guard let date = calendar.date(from: parts) else { return nil }
        // "Jan 2" read in late December is next year's.
        if m.year == nil, date < now.addingTimeInterval(-180 * 86400) { return calendar.date(byAdding: .year, value: 1, to: date) }
        return date
    }
}
