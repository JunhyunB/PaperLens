import SwiftUI
import AppKit
import PaperLensCore

@main
struct PaperLensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore.shared

    var body: some Scene {
        WindowGroup("PaperLens") {
            ContentView()
                .environmentObject(store)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 900)
        .commands { AppCommands(store: store) }

        Settings {
            SettingsView()
                .environmentObject(store)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (swift run) rather than from a .app bundle.
        NSApp.setActivationPolicy(.regular)
        AppStore.shared.applyTheme()
        // Started by the `paperlens` command: stay behind what the person is doing, and ask nothing.
        if !CommandInbox.launchedByCommand {
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { UpdateChecker.checkAtLaunch() }
        }
        CommandInbox.shared.start()
        keepShortcutsCurrent()
        DebugHooks.start()
    }

    /// SwiftUI only looks at `.disabled` of a menu item when its menu opens. Until then a shortcut finds the state
    /// from launch, when no paper was selected, and does nothing (⌘F, ⇧⌘E, ...). So: look before every ⌘ key.
    private func keepShortcutsCurrent() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.contains(.command) {
                for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { menu.delegate?.menuNeedsUpdate?(menu) }
            }
            return event
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) { AppStore.shared.refreshModels() }

    func applicationWillTerminate(_ notification: Notification) {
        CommandInbox.shared.stop()
        AppStore.shared.accounts.cancelAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for url in urls { AppStore.shared.addPaper(url.isFileURL ? url.path : url.absoluteString) }
        }
    }
}

struct AppCommands: Commands {
    @ObservedObject var store: AppStore

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("업데이트 확인... (지금 \(UpdateChecker.versionLabel))") { UpdateChecker.check(userInitiated: true) }
            Button("계정 로그인...") { store.openAccounts() }
            Button("처음 설정 다시 열기...") { store.showSetup = true }
        }
        CommandGroup(replacing: .newItem) {
            Button("논문 추가...") { store.showAddSheet = true }
                .keyboardShortcut("n", modifiers: .command)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("찾기...") { store.openFind() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(store.selectedID == nil)
            Button("다음 찾기") { store.find(backwards: false) }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(store.findQuery.isEmpty)
            Button("이전 찾기") { store.find(backwards: true) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(store.findQuery.isEmpty)
            Button("모든 논문에서 찾기...") { store.openSearch() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
        }
        CommandMenu("읽기") {
            Button(store.sidebarVisible ? "목록 접기" : "목록 펼치기") { store.sidebarVisible.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Button("메모와 질문 패널") { store.togglePanel() }
                .keyboardShortcut("0", modifiers: [.command, .option])
            Button(store.readerMode == .compare ? "번역만 보기" : "원문 대조") { store.toggleMode() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button(store.pdfPanelVisible ? "PDF 패널 닫기" : "PDF 패널") { store.pdfPanelVisible.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(store.selectedPDFURL == nil)
            Button("레이아웃 번역 PDF 대조") { store.setMode(.layoutPDF) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!store.selectedHasLayout)
            Divider()
            // Again at the same place takes the line away.
            Button("여기까지 읽음") { store.bookmarkHere() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(store.selectedID == nil)
            Button("읽던 곳으로 가기") { store.goToBookmark() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(store.selectedID.flatMap { store.bookmarks[$0] } == nil)
            Divider()
            Button("글자 크게") { store.adjustFontSize(1) }
                .keyboardShortcut("=", modifiers: .command)
            Button("글자 작게") { store.adjustFontSize(-1) }
                .keyboardShortcut("-", modifiers: .command)
        }
        CommandMenu("논문") {
            Button("번역 시작/재개") { store.translateSelected() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(store.selectedID == nil)
            Button("번역 취소") { store.cancelSelected() }
                .disabled(store.selectedID == nil || !store.isTranslatingSelected)
            Button("실패 문단 다시 시도") { store.retryFailedSelected() }
                .disabled(store.selectedID == nil)
            Button("PDF 제목 오인식 되돌리기") { store.repairHeadingsSelected() }
                .disabled(store.selectedID == nil || store.isTranslatingSelected || !store.selectedIsStructuredPDF)
            Button("PDF 그림·표 추출") { store.extractFiguresSelected() }
                .disabled(store.selectedID == nil || store.isTranslatingSelected || !store.selectedIsStructuredPDF)
            Button("웹 페이지 다시 읽기 (바뀐 문단만 번역)") { store.rereadWebSelected() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(store.selectedID == nil || !store.selectedIsWeb || store.isTranslatingSelected)
            Button("번역 PDF 다시 만들기") { store.renderSelected() }
                .disabled(store.selectedID == nil || !store.selectedHasLayout)
            Button("PDF 수식 복원 (LLM)") { store.restoreMathSelected() }
                .disabled(store.selectedID == nil || store.isTranslatingSelected || !store.selectedIsPDFSource)
            Button("현재 설정으로 다시 번역...") { store.retranslateSelected() }
                .keyboardShortcut("t", modifiers: [.command, .shift, .option])
                .disabled(store.selectedID == nil || store.isTranslatingSelected)
            Divider()
            Button("Vault로 내보내기") { store.exportSelected() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(store.selectedID == nil)
            Button("Finder에서 보기") { store.revealSelected() }
                .disabled(store.selectedID == nil)
        }
    }
}
