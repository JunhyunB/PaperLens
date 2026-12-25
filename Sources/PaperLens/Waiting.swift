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
                if let pause { self.failureLog.add("기다림", "\(Self.clock(pause.until))까지", pause.detail) }
            }
        }
    }

    func tryCallsNow() { Task { await calls.tryNow() } }

    /// "08:41", with the day when it is not today.
    static func clock(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB")))
        if Calendar.current.isDateInToday(date) { return time }
        if Calendar.current.isDateInTomorrow(date) { return "내일 \(time)" }
        return date.formatted(.dateTime.month(.defaultDigits).day().locale(Locale(identifier: "ko_KR"))) + " \(time)"
    }

    static func waitText(_ p: CallQueue.Pause) -> String {
        switch p.kind {
        case .limit:
            let name = CallTrouble.limitName(p.detail)
            return "\(name)를 다 썼습니다. " + (p.untilIsKnown ? "\(clock(p.until))에 이어서 번역" : "풀렸는지 \(clock(p.until))에 확인")
        case .busy: return "서버 혼잡 또는 연결 문제. \(clock(p.until))에 다시 시도"
        }
    }

    /// Says more than "번역 중" while a paper is not moving, or why it is not finished.
    func rowNote(_ entry: LibraryEntry) -> String? {
        if entry.status == .translating {
            if callPause != nil { return "기다리는 중 \(entry.done)/\(entry.total)" }
            return inLine.contains(entry.id) ? "차례 기다리는 중" : nil
        }
        return stopReasons[entry.id] != nil && entry.done < entry.total ? "멈춤 \(entry.done)/\(entry.total)" : nil
    }

    /// The failed paragraphs of a paper by reason, most frequent first.
    func failureReasons(_ id: String) -> [(reason: String, count: Int)] {
        guard let doc = document(for: id) else { return [] }
        let failed = doc.paper.translatableParagraphs().compactMap { doc.translation.paragraphs[$0.id] }.filter { $0.status == .failed }
        return Dictionary(grouping: failed) { $0.errorDetail ?? "이유가 저장되지 않았습니다 (\($0.error ?? "?"))" }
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
        Button("실패 이유") { open.toggle() }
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
                Text("번역이 멈춘 이유").font(.system(size: 13, weight: .semibold))
                Text(stop).foregroundStyle(PL.text2)
                Text("나머지 문단은 그대로 남아 있습니다. \"이어서 번역\"을 누르면 멈춘 곳부터 합니다.").foregroundStyle(PL.muted)
            }
            if !reasons.isEmpty {
                Text("실패한 문단 \(reasons.map(\.count).reduce(0, +))개").font(.system(size: 13, weight: .semibold))
                ForEach(reasons.prefix(5), id: \.reason) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(r.count)개").monospacedDigit().foregroundStyle(PL.warn).frame(minWidth: 34, alignment: .trailing)
                        Text(r.reason).foregroundStyle(PL.text2)
                    }
                }
            }
            HStack(spacing: 8) {
                if !reasons.isEmpty {
                    Button("실패한 문단 다시 번역") { close(); store.retryFailed(id) }.buttonStyle(PlainCardStyle(height: 28))
                }
                if FileManager.default.fileExists(atPath: store.failureLog.url.path) {
                    Button("전체 기록 보기") { close(); store.openFailureLog() }.buttonStyle(PlainCardStyle(height: 28))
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
