import SwiftUI
import AppKit
import PaperLensCore

// What the app says and keeps when translation calls have to wait or fail.

extension AppStore {
    /// Calls of all papers together. Three papers at three calls each ran without trouble.
    static let callLimit = 9

    func followPauses() {
        Task { [weak self, pauses = calls.pauses] in
            for await pause in pauses {
                guard let self else { return }
                self.callPause = pause
                if let pause { self.failureLog.add(L("Waiting"), L("until \(Self.clock(pause.until))"), pause.detail) }
            }
        }
    }

    func tryCallsNow() { Task { await calls.tryNow() } }

    /// "08:41", with the day when it is not today.
    static func clock(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB")))
        if Calendar.current.isDateInToday(date) { return time }
        if Calendar.current.isDateInTomorrow(date) { return L("tomorrow \(time)") }
        return date.formatted(.dateTime.month(.defaultDigits).day().locale(UILanguage.current.locale)) + " \(time)"
    }

    static func waitText(_ p: CallQueue.Pause) -> String {
        switch p.kind {
        case .limit:
            let name = CallTrouble.limitName(p.detail)
            return L("The \(name) is used up. ") + (p.untilIsKnown ? L("Going on at \(clock(p.until))") : L("Checking again at \(clock(p.until))"))
        case .busy: return L("The servers are busy or out of reach. Trying again at \(clock(p.until))")
        }
    }

    /// Says more than "번역 중" while a paper is not moving, or why it is not finished.
    func rowNote(_ entry: LibraryEntry) -> String? {
        if entry.status == .translating {
            if callPause != nil { return L("Waiting \(entry.done)/\(entry.total)") }
            return inLine.contains(entry.id) ? L("Waiting for its turn") : nil
        }
        return stopReasons[entry.id] != nil && entry.done < entry.total ? L("Stopped \(entry.done)/\(entry.total)") : nil
    }

    /// The failed paragraphs of a paper by reason, most frequent first.
    func failureReasons(_ id: String) -> [(reason: String, count: Int)] {
        guard let doc = document(for: id) else { return [] }
        let failed = doc.paper.translatableParagraphs().compactMap { doc.translation.paragraphs[$0.id] }.filter { $0.status == .failed }
        return Dictionary(grouping: failed) { $0.errorDetail ?? L("No reason was saved (\($0.error ?? "?"))") }
            .map { ($0.key, $0.value.count) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }
    }

    func openFailureLog() { NSWorkspace.shared.open(failureLog.url) }
}

/// "실패 이유": why paragraphs failed or why the translation stopped.
struct FailureReasonsButton: View {
    @EnvironmentObject var store: AppStore
    let id: String
    @State private var open = false

    var body: some View {
        Button(L("Why it failed")) { open.toggle() }
            .buttonStyle(PlainCardStyle(height: 26)).fixedSize()
            .popover(isPresented: $open, arrowEdge: .bottom) { FailureReasons(id: id) { open = false }.environmentObject(store) }
    }
}

struct FailureReasons: View {
    @EnvironmentObject var store: AppStore
    let id: String
    let close: () -> Void

    var body: some View {
        let reasons = store.failureReasons(id)
        VStack(alignment: .leading, spacing: 12) {
            if let stop = store.stopReasons[id] {
                Text(L("Why the translation stopped")).font(.system(size: 13, weight: .semibold))
                Text(stop).foregroundStyle(PL.text2)
                Text(L("The other paragraphs are untouched. \"Continue\" goes on from where it stopped.")).foregroundStyle(PL.muted)
            }
            if !reasons.isEmpty {
                Text(L("\(reasons.map(\.count).reduce(0, +), "failed paragraph")")).font(.system(size: 13, weight: .semibold))
                ForEach(reasons.prefix(5), id: \.reason) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(L("\(r.count)")).monospacedDigit().foregroundStyle(PL.warn).frame(minWidth: 34, alignment: .trailing)
                        Text(r.reason).foregroundStyle(PL.text2)
                    }
                }
            }
            HStack(spacing: 8) {
                if !reasons.isEmpty {
                    Button(L("Translate Failed Paragraphs Again")) { close(); store.retryFailed(id) }.buttonStyle(PlainCardStyle(height: 28))
                }
                if FileManager.default.fileExists(atPath: store.failureLog.url.path) {
                    Button(L("Open the Log")) { close(); store.openFailureLog() }.buttonStyle(PlainCardStyle(height: 28))
                }
            }
        }
        .font(.system(size: 12.5))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 400, alignment: .leading)
    }
}
