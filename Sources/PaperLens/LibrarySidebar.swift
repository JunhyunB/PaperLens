import SwiftUI
import UniformTypeIdentifiers
import PaperLensCore

struct LibrarySidebar: View {
    @EnvironmentObject var store: AppStore
    @State private var dropTargeted = false

    var body: some View {
        List(selection: $store.selectedID) {
            ForEach(store.library) { entry in
                LibraryRow(entry: entry, active: store.activeTaskIDs.contains(entry.id))
                    .tag(entry.id)
                    .contextMenu {
                        Button("번역 시작/재개") { store.translate(entry.id) }
                            .disabled(store.activeTaskIDs.contains(entry.id))
                        Button("번역 취소") { store.cancel(entry.id) }
                            .disabled(!store.activeTaskIDs.contains(entry.id))
                        Button("Vault로 내보내기") { store.exportToVault(entry.id) }
                        Divider()
                        Button("Finder에서 보기") { store.selectedID = entry.id; store.revealSelected() }
                        if let note = entry.vaultNotePath {
                            Button("Obsidian 노트 열기") { NSWorkspace.shared.open(URL(fileURLWithPath: note)) }
                        }
                        Divider()
                        Button("라이브러리에서 삭제", role: .destructive) { store.remove(entry.id) }
                    }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if store.library.isEmpty {
                Text("논문이 없습니다\n⌘N 으로 추가")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2).padding(4)
            }
        }
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text(summary).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { store.showAddSheet = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private var summary: String {
        let n = store.library.count
        let translating = store.activeTaskIDs.count
        return translating > 0 ? "\(n)편 · 작업 중 \(translating)" : "\(n)편"
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                    guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in store.addPaper(url.path) }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                    guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in store.addPaper(url.absoluteString) }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { item, _ in
                    let text = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                    guard let text else { return }
                    Task { @MainActor in store.addPaper(text) }
                }
                return true
            }
        }
        return false
    }
}

struct LibraryRow: View {
    let entry: LibraryEntry
    let active: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.title)
                .lineLimit(2)
                .font(.body)
            HStack(spacing: 6) {
                if active { ProgressView().controlSize(.mini) }
                if entry.layout == true {
                    Text("레이아웃")
                        .font(.caption2)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
                Text(entry.arxivId ?? "")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text(entry.progressText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            }
            if entry.total > 0 {
                ProgressView(value: Double(entry.done), total: Double(entry.total))
                    .controlSize(.small)
                    .tint(entry.failed > 0 ? .orange : .accentColor)
            }
        }
        .padding(.vertical, 3)
    }

    private var statusColor: Color {
        switch entry.status {
        case .failed: return .red
        case .translating, .importing: return .accentColor
        case .ready: return .secondary
        }
    }
}
