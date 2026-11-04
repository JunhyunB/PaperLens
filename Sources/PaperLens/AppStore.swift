import Foundation
import AppKit
import PaperLensCore

enum ReaderMode: String {
    case translation
    case compare
    /// Layout-preserving papers: translated PDF beside the original, sentence click/hover linked.
    case layoutPDF
}

struct LibraryEntry: Codable, Identifiable, Hashable {
    enum Status: Codable, Hashable {
        case importing
        case translating
        case ready
        case failed(String)
    }

    var id: String
    var title: String
    var arxivId: String?
    var directoryName: String
    var addedAt: Date
    var status: Status
    var done = 0
    var total = 0
    var failed = 0
    var vaultNotePath: String?
    /// Layout-preserving PDF paper (layout.json + translated.pdf).
    var layout: Bool?

    var progressText: String {
        switch status {
        case .importing: return "가져오는 중"
        case .translating: return "번역 중 \(done)/\(total)"
        case .ready:
            if total == 0 { return "번역 전" }
            if failed > 0 { return "\(done)/\(total) (실패 \(failed))" }
            return done == total ? "번역 완료" : "\(done)/\(total)"
        case .failed(let msg): return "실패: \(msg)"
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()

    @Published var settings: AppSettings {
        didSet {
            if settings != oldValue {
                settings.save()
                providerHolder.set(settings.makeProvider())
            }
        }
    }
    /// Thread-safe snapshot of the provider built from the current settings; runners read it per batch.
    private let providerHolder = ProviderHolder()
    @Published private(set) var library: [LibraryEntry] = []
    @Published var selectedID: String? { didSet { if selectedID != oldValue { selectionChanged() } } }
    @Published var readerMode: ReaderMode = .translation
    @Published var pdfPanelVisible = false
    @Published var showAddSheet = false
    @Published var statusMessage: String?
    @Published private(set) var activeTaskIDs: Set<String> = []
    @Published var pdfJump: PDFJump?
    @Published var health: [String: ProviderHealth] = [:]
    @Published var checkingHealth = false
    @Published var codexCatalog: ModelCatalog.CodexCatalog?
    @Published var claudeModels: [ModelOption] = ModelCatalog.claude()
    /// Render index of each layout paper's translated PDF (sentence rectangles on both sides).
    @Published private(set) var layoutIndexes: [String: LayoutRenderIndex] = [:]
    /// Bumped whenever a translated PDF is rewritten, so the PDF view reloads it.
    @Published private(set) var layoutReloadToken = 0
    @Published private(set) var renderingIDs: Set<String> = []
    private var layoutModels: [String: LayoutModel] = [:]
    private var lastRenderAt: [String: Date] = [:]

    let reader = ReaderController()
    let rootDirectory: URL
    let papersDirectory: URL
    private(set) var readerDirectory: URL?
    private var tasks: [String: Task<Void, Never>] = [:]
    private var documents: [String: PaperDocument] = [:]
    private var statusTimer: Timer?

    struct PDFJump: Equatable {
        /// Sentence texts to find and highlight, in order. The first one is scrolled into view.
        var texts: [String]
        /// 0-based page index the paragraph came from (PDF-fallback papers), searched first.
        var pageHint: Int?
        var token: Int
    }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        rootDirectory = support.appendingPathComponent("PaperLens", isDirectory: true)
        papersDirectory = rootDirectory.appendingPathComponent("papers", isDirectory: true)
        settings = AppSettings.load()
        providerHolder.set(settings.makeProvider())
        refreshModelCatalog()
        try? FileManager.default.createDirectory(at: papersDirectory, withIntermediateDirectories: true)
        loadLibrary()
        do {
            readerDirectory = try ReaderBundle.install(into: rootDirectory)
        } catch {
            statusMessage = "reader 설치 실패: \(error.localizedDescription)"
        }
        reader.delegate = self
        if let readerDirectory {
            reader.loadPage(readerDirectory: readerDirectory, readAccess: rootDirectory)
        }
        // Any paper left "translating" by a previous run is just pending now.
        for i in library.indices where library[i].status == .translating || library[i].status == .importing {
            library[i].status = .ready
        }
        refreshProgressFromDisk()
    }

    // MARK: - Library persistence

    private var libraryURL: URL { rootDirectory.appendingPathComponent("library.json") }

    private func loadLibrary() {
        guard let data = try? Data(contentsOf: libraryURL),
              let list = try? JSONCoding.decoder.decode([LibraryEntry].self, from: data) else { return }
        library = list.sorted { $0.addedAt > $1.addedAt }
    }

    private func saveLibrary() {
        if let data = try? JSONCoding.encoder.encode(library) { try? data.write(to: libraryURL, options: .atomic) }
    }

    func entry(_ id: String) -> LibraryEntry? { library.first { $0.id == id } }

    private func update(_ id: String, _ change: (inout LibraryEntry) -> Void) {
        guard let i = library.firstIndex(where: { $0.id == id }) else { return }
        change(&library[i])
        saveLibrary()
    }

    func directory(for entry: LibraryEntry) -> URL {
        papersDirectory.appendingPathComponent(entry.directoryName, isDirectory: true)
    }

    func document(for id: String) -> PaperDocument? {
        if let cached = documents[id] { return cached }
        guard let entry = entry(id), let doc = try? PaperDocument.load(from: directory(for: entry)) else { return nil }
        documents[id] = doc
        return doc
    }

    private func refreshProgressFromDisk() {
        for entry in library {
            guard let doc = document(for: entry.id) else { continue }
            let p = doc.progress
            update(entry.id) { $0.done = p.done; $0.total = p.total; $0.failed = p.failed }
        }
    }

    // MARK: - Selection and reader

    var selectedEntry: LibraryEntry? { selectedID.flatMap(entry) }
    var isTranslatingSelected: Bool { selectedID.map { activeTaskIDs.contains($0) } ?? false }

    var selectedPDFURL: URL? {
        guard let entry = selectedEntry, let doc = document(for: entry.id), let pdf = doc.paper.meta.pdfPath else { return nil }
        let url = directory(for: entry).appendingPathComponent(pdf)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func selectionChanged() {
        pdfJump = nil
        guard let id = selectedID, let entry = entry(id), let doc = document(for: id) else { return }
        update(id) { $0.addedAt = $0.addedAt } // no-op keeps ordering stable
        if hasLayout(id) {
            if translatedPDFURL(for: id) != nil { readerMode = .layoutPDF }
            else if readerMode == .layoutPDF { readerMode = .translation }
            // The PDF was rendered from an older translation: redo it now.
            if let p = Optional(doc.progress), p.done > 0, layoutIndex(for: id)?.translationStamp != doc.translationStamp, tasks[id] == nil {
                renderTranslatedPDF(id)
            }
        } else if readerMode == .layoutPDF {
            readerMode = .translation
        }
        reader.load(document: doc, basePath: directory(for: entry), mode: readerJSMode,
                    fontSize: settings.fontSize, theme: settings.theme)
        if selectedPDFURL == nil { pdfPanelVisible = false }
    }

    /// The web reader only knows translation/compare.
    private var readerJSMode: String { readerMode == .compare ? "compare" : "translation" }

    func toggleMode() {
        readerMode = readerMode == .compare ? .translation : .compare
        reader.setMode(readerJSMode)
    }

    func setMode(_ mode: ReaderMode) {
        guard mode != readerMode else { return }
        if mode == .layoutPDF, selectedID.map({ translatedPDFURL(for: $0) }) == nil { flash("번역 PDF가 아직 없습니다 (번역이 끝나면 만들어집니다)"); return }
        readerMode = mode
        reader.setMode(readerJSMode)
    }

    // MARK: - Layout-preserving papers

    func hasLayout(_ id: String) -> Bool {
        entry(id)?.layout == true || document(for: id)?.paper.meta.layoutPath != nil
    }

    var selectedHasLayout: Bool { selectedID.map(hasLayout) ?? false }

    func translatedPDFURL(for id: String) -> URL? {
        guard let entry = entry(id) else { return nil }
        let url = directory(for: entry).appendingPathComponent(TranslatedPDFRenderer.pdfFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func layoutModel(for id: String) -> LayoutModel? {
        if let cached = layoutModels[id] { return cached }
        guard let entry = entry(id), let model = try? LayoutModel.load(from: directory(for: entry)) else { return nil }
        layoutModels[id] = model
        return model
    }

    func layoutIndex(for id: String) -> LayoutRenderIndex? {
        if let cached = layoutIndexes[id] { return cached }
        guard let entry = entry(id), let index = try? LayoutRenderIndex.load(from: directory(for: entry)) else { return nil }
        layoutIndexes[id] = index
        return index
    }

    func renderSelected() {
        guard let id = selectedID else { return }
        renderTranslatedPDF(id)
    }

    /// Rewrites translated.pdf and the sentence index from the current translation (background).
    func renderTranslatedPDF(_ id: String, then: (() -> Void)? = nil) {
        guard !renderingIDs.contains(id), let entry = entry(id), let doc = document(for: id),
              let layout = layoutModel(for: id), let pdfPath = doc.paper.meta.pdfPath else { then?(); return }
        let dir = directory(for: entry)
        let pdfURL = dir.appendingPathComponent(pdfPath)
        renderingIDs.insert(id)
        lastRenderAt[id] = Date()
        Task { [weak self] in
            let outcome: Result<TranslatedPDFRenderer.Result, Error> = await Task.detached {
                Result { try TranslatedPDFRenderer.render(document: doc, layout: layout, pdfURL: pdfURL, directory: dir) }
            }.value
            await MainActor.run { self?.renderFinished(id, outcome: outcome, then: then) }
        }
    }

    private func renderFinished(_ id: String, outcome: Result<TranslatedPDFRenderer.Result, Error>, then: (() -> Void)?) {
        renderingIDs.remove(id)
        switch outcome {
        case .success(let r):
            if let entry = entry(id) { layoutIndexes[id] = try? LayoutRenderIndex.load(from: directory(for: entry)) }
            layoutReloadToken += 1
            flash("번역 PDF 갱신: \(r.rendered.count)문단" + (r.overflow.isEmpty ? "" : ", 넘침 \(r.overflow.count)"))
            if selectedID == id, hasLayout(id), readerMode != .layoutPDF, tasks[id] == nil { readerMode = .layoutPDF }
        case .failure(let error):
            flash("번역 PDF 생성 실패: \(error.localizedDescription)")
        }
        then?()
    }

    func adjustFontSize(_ delta: Int) {
        settings.fontSize = min(28, max(12, settings.fontSize + delta))
        reader.setFontSize(settings.fontSize)
    }

    func applyTheme() { reader.setTheme(settings.theme) }

    // MARK: - Adding papers

    func addPaper(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.lowercased().hasSuffix(".pdf"), FileManager.default.fileExists(atPath: trimmed) {
            addPDF(URL(fileURLWithPath: trimmed))
            return
        }
        guard let id = ArxivID(parsing: trimmed) else {
            flash("arXiv id를 찾을 수 없습니다: \(trimmed)")
            return
        }
        addArxiv(id, localPDF: nil)
    }

    private func addArxiv(_ id: ArxivID, localPDF: URL?) {
        if let existing = entry(id.base) {
            selectedID = existing.id
            flash("이미 라이브러리에 있습니다")
            return
        }
        let entry = LibraryEntry(id: id.base, title: id.description, arxivId: id.base, directoryName: id.slug,
                                 addedAt: Date(), status: .importing)
        library.insert(entry, at: 0)
        saveLibrary()
        selectedID = entry.id
        let dir = directory(for: entry)
        var options = ArxivHTMLImporter.Options()
        options.downloadPDF = settings.downloadPDF && localPDF == nil
        let task = Task { [weak self] in
            do {
                var doc = try await ArxivHTMLImporter().importPaper(id: id, into: dir, options: options) { line in
                    Task { @MainActor [weak self] in self?.statusMessage = line }
                }
                if let localPDF, doc.paper.meta.pdfPath == nil {
                    let target = dir.appendingPathComponent("paper.pdf")
                    try? FileManager.default.removeItem(at: target)
                    if (try? FileManager.default.copyItem(at: localPDF, to: target)) != nil {
                        doc.paper.meta.pdfPath = "paper.pdf"
                        try? doc.save(to: dir)
                    }
                }
                await MainActor.run { self?.importFinished(entry.id, document: doc) }
            } catch {
                await MainActor.run { self?.importFailed(entry.id, error: error) }
            }
        }
        tasks[entry.id] = task
        activeTaskIDs.insert(entry.id)
    }

    func addPDF(_ url: URL, layout: Bool? = nil) {
        let useLayout = layout ?? settings.pdfLayoutMode
        // arXiv stamp on the first page -> HTML import (better structure), keep the PDF for the panel.
        if !useLayout, let id = PDFImporter.detectArxivID(at: url) ?? ArxivID(parsing: url.lastPathComponent) {
            addArxiv(id, localPDF: url)
            return
        }
        let hash = Hashing.sha256((try? Data(contentsOf: url)) ?? Data())
        let entryID = (useLayout ? "pdfl-" : "pdf-") + String(hash.prefix(12))
        if let existing = entry(entryID) {
            selectedID = existing.id
            flash("이미 라이브러리에 있습니다")
            return
        }
        var entry = LibraryEntry(id: entryID, title: url.deletingPathExtension().lastPathComponent, arxivId: nil,
                                 directoryName: entryID, addedAt: Date(), status: .importing)
        entry.layout = useLayout
        library.insert(entry, at: 0)
        saveLibrary()
        selectedID = entry.id
        let dir = directory(for: entry)
        let task = Task { [weak self] in
            do {
                let doc: PaperDocument
                if useLayout {
                    doc = try await Task.detached { try LayoutExtractor.importPaper(pdfURL: url, into: dir).0 }.value
                } else {
                    doc = try await Task.detached { try PDFImporter.importPaper(pdfURL: url, into: dir) }.value
                }
                await MainActor.run { self?.importFinished(entry.id, document: doc) }
            } catch {
                await MainActor.run { self?.importFailed(entry.id, error: error) }
            }
        }
        tasks[entry.id] = task
        activeTaskIDs.insert(entry.id)
    }

    private func importFinished(_ id: String, document: PaperDocument) {
        tasks[id] = nil
        activeTaskIDs.remove(id)
        documents[id] = document
        let p = document.progress
        update(id) {
            $0.title = document.paper.title.text
            $0.arxivId = document.paper.arxivId ?? $0.arxivId
            $0.status = .ready
            $0.done = p.done; $0.total = p.total; $0.failed = p.failed
        }
        layoutModels[id] = nil
        flash("가져오기 완료: \(document.paper.title.text)")
        if selectedID == id { selectionChanged() }
        if settings.autoTranslate {
            if document.paper.source == .pdf, settings.restorePDFMath { restoreMath(id, thenTranslate: true) } else { translate(id) }
        }
    }

    // MARK: - PDF math restoration

    var selectedIsPDFSource: Bool {
        selectedID.flatMap(document(for:))?.paper.source == .pdf
    }

    /// Structural PDF import (headings/figures heuristics apply); layout papers keep the PDF as is.
    var selectedIsStructuredPDF: Bool { selectedIsPDFSource && !selectedHasLayout }

    /// Demotes body lines that the PDF import mistook for section headings.
    func repairHeadingsSelected() {
        guard let id = selectedID, tasks[id] == nil, let entry = entry(id), var doc = document(for: id) else { return }
        let n = PDFImporter.repairFalseHeadings(in: &doc.paper)
        guard n > 0 else { flash("되돌릴 제목이 없습니다"); return }
        do {
            try doc.save(to: directory(for: entry))
            documents[id] = doc
            flash("제목 오인식 \(n)개를 문단으로 되돌렸습니다")
            if selectedID == id { selectionChanged() }
        } catch {
            flash("저장 실패: \(error.localizedDescription)")
        }
    }

    /// Cuts figure/table images out of the PDF at caption positions (PDF-fallback papers).
    func extractFiguresSelected() {
        guard let id = selectedID, tasks[id] == nil, let entry = entry(id), var doc = document(for: id),
              let pdfPath = doc.paper.meta.pdfPath else { return }
        let dir = directory(for: entry)
        do {
            let result = try PDFFigureExtractor.extract(document: &doc, pdfURL: dir.appendingPathComponent(pdfPath), directory: dir)
            try doc.save(to: dir)
            documents[id] = doc
            flash("그림 추출: \(result.extracted.count)개" + (result.skipped.isEmpty ? "" : ", 건너뜀 \(result.skipped.count)개"))
            if selectedID == id { selectionChanged() }
        } catch {
            flash("그림 추출 실패: \(error.localizedDescription)")
        }
    }

    func restoreMathSelected() {
        guard let id = selectedID else { return }
        restoreMath(id, thenTranslate: true)
    }

    /// Rebuilds garbled PDF math as LaTeX through the current engine, then (optionally) translates.
    func restoreMath(_ id: String, thenTranslate: Bool) {
        guard tasks[id] == nil, let entry = entry(id), let doc = document(for: id) else { return }
        let candidates = MathRestorer.candidates(in: doc).count
        guard candidates > 0 else {
            flash("수식 복원이 필요한 문단이 없습니다")
            if thenTranslate { translate(id) }
            return
        }
        let dir = directory(for: entry)
        let holder = providerHolder
        var options = RestorationOptions()
        options.concurrency = max(1, settings.concurrency)
        update(id) { $0.status = .translating }
        flash("수식 복원 시작: \(candidates)문단")
        let runner = MathRestorationRunner(document: doc, directory: dir, providerFactory: { holder.get() })
        let task = Task { [weak self] in
            do {
                let result = try await runner.run(options: options) { event in
                    Task { @MainActor [weak self] in
                        switch event {
                        case .batchFinished(let applied, let rejected, _):
                            self?.statusMessage = "수식 복원: \(applied.count)문단 적용" + (rejected.isEmpty ? "" : ", \(rejected.count) 거부")
                        case .batchFailed(_, let error): self?.flash("수식 복원 실패: \(error)")
                        default: break
                        }
                    }
                }
                await MainActor.run { self?.restorationFinished(id, document: result, thenTranslate: thenTranslate) }
            } catch {
                await MainActor.run {
                    self?.tasks[id] = nil
                    self?.activeTaskIDs.remove(id)
                    self?.update(id) { $0.status = .ready }
                    self?.flash("수식 복원 중단: \(error.localizedDescription)")
                }
            }
        }
        tasks[id] = task
        activeTaskIDs.insert(id)
    }

    private func restorationFinished(_ id: String, document: PaperDocument, thenTranslate: Bool) {
        tasks[id] = nil
        activeTaskIDs.remove(id)
        documents[id] = document
        let restored = document.paper.meta.restoredMath?.count ?? 0
        update(id) { $0.status = .ready; let p = document.progress; $0.done = p.done; $0.total = p.total; $0.failed = p.failed }
        flash("수식 복원 완료: 누적 \(restored)문단")
        if selectedID == id { selectionChanged() }
        if thenTranslate { translate(id) }
    }

    private func importFailed(_ id: String, error: Error) {
        tasks[id] = nil
        activeTaskIDs.remove(id)
        update(id) { $0.status = .failed(error.localizedDescription) }
        flash("가져오기 실패: \(error.localizedDescription)")
    }

    // MARK: - Translation

    func translateSelected() { if let id = selectedID { translate(id) } }
    func cancelSelected() { if let id = selectedID { cancel(id) } }
    func retryFailedSelected() {
        guard let id = selectedID, let doc = document(for: id) else { return }
        let failed = Set(doc.translation.paragraphs.values.filter { $0.status == .failed }.map(\.paragraphId))
        guard !failed.isEmpty else { flash("실패한 문단이 없습니다"); return }
        translate(id, only: failed)
    }

    /// "codex · gpt-6.1-sol · low" for the toolbar.
    var engineLabel: String {
        if settings.providerID == "codex-cli" {
            let model = settings.codexModel.isEmpty ? (codexCatalog?.defaultModel ?? "기본") : settings.codexModel
            let effort = settings.codexEffort.isEmpty ? "" : " · \(settings.codexEffort)"
            return "codex · \(model)\(effort)"
        }
        return "claude · \(settings.claudeModel.isEmpty ? "기본" : settings.claudeModel)"
    }

    /// Discards the existing translation and redoes the whole paper with the current engine and model.
    func retranslateSelected() {
        guard let id = selectedID, let entry = entry(id) else { return }
        if tasks[id] != nil { flash("번역이 진행 중입니다. 먼저 취소하세요."); return }
        let alert = NSAlert()
        alert.messageText = "현재 설정으로 다시 번역"
        alert.informativeText = "\(entry.title)\n\n기존 번역을 버리고 \(engineLabel) 로 전체를 다시 번역합니다. 번역된 문단부터 차례로 바뀌며, CLI 사용량이 다시 소모됩니다."
        alert.addButton(withTitle: "다시 번역")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        translate(id, force: true)
    }

    func translate(_ id: String, only: Set<String>? = nil, force: Bool = false) {
        guard tasks[id] == nil, let entry = entry(id), let doc = document(for: id) else { return }
        let dir = directory(for: entry)
        let holder = providerHolder
        var options = TranslationOptions()
        options.concurrency = max(1, settings.concurrency)
        options.onlyParagraphIDs = only
        options.force = force
        update(id) { $0.status = .translating }
        let runner = TranslationRunner(document: doc, directory: dir, providerFactory: { holder.get() })
        let task = Task { [weak self] in
            do {
                let result = try await runner.run(options: options) { event in
                    Task { @MainActor [weak self] in self?.handle(event, for: id) }
                }
                await MainActor.run { self?.translationFinished(id, document: result) }
            } catch {
                await MainActor.run { self?.translationFailed(id, error: error) }
            }
        }
        tasks[id] = task
        activeTaskIDs.insert(id)
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
    }

    private func handle(_ event: TranslationEvent, for id: String) {
        switch event {
        case .started(let total, let batches):
            if total == 0 { flash("번역할 문단이 없습니다") } else { flash("번역 시작: \(total)문단, \(batches)배치") }
        case .paragraphUpdated(let t):
            documents[id]?.translation.paragraphs[t.paragraphId] = t
            if let p = documents[id]?.progress {
                update(id) { $0.done = p.done; $0.total = p.total; $0.failed = p.failed }
            }
            if selectedID == id { reader.updateParagraphs([t]) }
        case .batchFailed(_, let error):
            flash("배치 실패: \(error)")
        case .log(let line):
            statusMessage = line
        case .batchFinished:
            if hasLayout(id), Date().timeIntervalSince(lastRenderAt[id] ?? .distantPast) > 25 { renderTranslatedPDF(id) }
        case .batchStarted, .finished:
            break
        }
    }

    private func translationFinished(_ id: String, document: PaperDocument) {
        tasks[id] = nil
        activeTaskIDs.remove(id)
        documents[id] = document
        let p = document.progress
        update(id) { $0.status = .ready; $0.done = p.done; $0.total = p.total; $0.failed = p.failed }
        flash(p.failed > 0 ? "번역 끝: \(p.done)/\(p.total) (실패 \(p.failed))" : "번역 완료: \(p.done)/\(p.total)")
        let export = settings.autoExport && p.done == p.total && p.total > 0
        if hasLayout(id) {
            renderTranslatedPDF(id) { [weak self] in if export { self?.exportToVault(id) } }
        } else if export {
            exportToVault(id)
        }
    }

    private func translationFailed(_ id: String, error: Error) {
        tasks[id] = nil
        activeTaskIDs.remove(id)
        update(id) { $0.status = .ready }
        if let doc = try? PaperDocument.load(from: directory(for: entry(id)!)) { documents[id] = doc }
        flash(error is CancellationError || (error as? TranslationError)?.code == "CANCELLED" ? "번역 취소됨" : "번역 중단: \(error.localizedDescription)")
    }

    // MARK: - Vault

    func exportSelected() { if let id = selectedID { exportToVault(id) } }

    func exportToVault(_ id: String) {
        guard let entry = entry(id), let doc = document(for: id) else { return }
        guard let config = settings.vaultConfig else { flash("설정에서 vault 경로를 지정하세요"); return }
        do {
            let result = try VaultExporter.export(document: doc, paperDirectory: directory(for: entry), config: config)
            update(id) { $0.vaultNotePath = result.noteURL.path }
            flash(result.createdNote ? "vault 노트 생성: \(result.noteURL.lastPathComponent)" : "vault 노트 갱신: \(result.noteURL.lastPathComponent)")
        } catch {
            flash("vault 내보내기 실패: \(error.localizedDescription)")
        }
    }

    // MARK: - Misc

    func revealSelected() {
        guard let entry = selectedEntry else { return }
        NSWorkspace.shared.activateFileViewerSelecting([directory(for: entry)])
    }

    func remove(_ id: String) {
        cancel(id)
        guard let entry = entry(id) else { return }
        try? FileManager.default.removeItem(at: directory(for: entry))
        documents[id] = nil
        layoutModels[id] = nil
        layoutIndexes[id] = nil
        library.removeAll { $0.id == id }
        saveLibrary()
        if selectedID == id { selectedID = library.first?.id }
    }

    func checkHealth() {
        checkingHealth = true
        let providers: [any TranslationProvider] = [
            ClaudeCLIProvider(model: settings.claudeModel, executableOverride: settings.claudePath.isEmpty ? nil : settings.claudePath),
            CodexCLIProvider(model: nil, executableOverride: settings.codexPath.isEmpty ? nil : settings.codexPath),
        ]
        Task { [weak self] in
            var result: [String: ProviderHealth] = [:]
            for p in providers { result[p.id] = await p.healthCheck() }
            await MainActor.run { self?.health = result; self?.checkingHealth = false }
        }
    }

    func refreshModelCatalog() {
        codexCatalog = ModelCatalog.codex()
        claudeModels = ModelCatalog.claude()
    }

    func flash(_ message: String) {
        statusMessage = message
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.statusMessage = nil }
        }
    }
}

// MARK: - Reader events

extension AppStore: ReaderControllerDelegate {
    func readerDidBecomeReady() {}

    func readerDidClickParagraph(_ paragraphID: String, group: String?, sentenceID: String?) {
        guard let doc = selectedID.flatMap(document(for:)), let p = doc.paper.paragraph(id: paragraphID) else { return }
        guard pdfPanelVisible, selectedPDFURL != nil else { return }
        let sentences = Self.clickedSourceSentences(paragraph: p, translation: doc.translation.paragraphs[paragraphID],
                                                    group: group, sentenceID: sentenceID)
        let texts = sentences.map { $0.text.replacingOccurrences(of: "⟦m\\d+⟧", with: " ", options: .regularExpression) }
            .map { TextNormalizer.collapseWhitespace($0) }
            .filter { !$0.isEmpty }
        guard !texts.isEmpty else { return }
        var hint: Int? = nil
        if let sid = p.sourceId, sid.hasPrefix("page:") { hint = Int(sid.dropFirst(5)) }
        pdfJump = PDFJump(texts: texts, pageHint: hint, token: (pdfJump?.token ?? 0) + 1)
    }

    /// Maps a clicked reader element (a source sentence, a translated sentence group, or the paragraph)
    /// back to the source sentences it covers.
    static func clickedSourceSentences(paragraph p: Paragraph, translation t: TranslatedParagraph?,
                                       group: String?, sentenceID: String?) -> [Sentence] {
        if let sentenceID, let s = p.sentences.first(where: { $0.id == sentenceID }) { return [s] }
        guard let group, let colon = group.lastIndex(of: ":") else { return Array(p.sentences.prefix(1)) }
        let key = group[group.index(after: colon)...]
        if key == "*" { return p.sentences }
        if key.hasPrefix("u"), let i = Int(key.dropFirst()), i < p.sentences.count { return [p.sentences[i]] }
        guard let t, let k = Int(key), k < t.sentences.count else { return Array(p.sentences.prefix(1)) }
        // Expand through shared source ids (n:m groups).
        var ids = Set(t.sentences[k].src)
        var changed = true
        while changed {
            changed = false
            for s in t.sentences where !ids.isDisjoint(with: s.src) && !ids.isSuperset(of: s.src) {
                ids.formUnion(s.src); changed = true
            }
        }
        let picked = p.sentences.filter { ids.contains($0.id) }
        return picked.isEmpty ? Array(p.sentences.prefix(1)) : picked
    }

    func readerDidRequestRetry(_ paragraphID: String) {
        guard let id = selectedID else { return }
        translate(id, only: [paragraphID])
    }

    func readerTopParagraphChanged(_ paragraphID: String) {}

    func readerDidOpenImage(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}


/// Lets background translation batches read the provider that matches the latest settings.
final class ProviderHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var provider: (any TranslationProvider)?

    func set(_ p: any TranslationProvider) {
        lock.lock(); provider = p; lock.unlock()
    }

    func get() -> any TranslationProvider {
        lock.lock(); defer { lock.unlock() }
        return provider ?? ClaudeCLIProvider()
    }
}
