import Foundation
import PaperLensCore

/// Figures that did not come when a paper was added are downloaded later: at launch, some minutes after
/// the import, or when somebody presses "다시 받기" in the text.
extension AppStore {
    func hasMissingImages(_ id: String) -> Bool {
        guard let entry = entry(id), entry.arxivId != nil, let paper = document(for: id)?.paper,
              [.arxivHTML, .ar5iv].contains(paper.source) else { return false }
        return !paper.missingImages(in: directory(for: entry)).isEmpty
    }

    /// All papers, one after the other. A paper is asked for once a day, so a figure that is gone for good
    /// does not send a request at every launch.
    func fetchAllMissingImages() {
        let ids = library.map(\.id).filter { hasMissingImages($0) && !askedForImagesToday($0) }
        guard !ids.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            for id in ids {
                fetchMissingImages(id)
                await imageTasks[id]?.value
            }
        }
    }

    /// - asked: somebody pressed the button, so the outcome is told.
    func fetchMissingImages(_ id: String, asked: Bool = false, after delay: Double = 0) {
        guard asked || imageTasks[id] == nil, let entry = entry(id), let paper = document(for: id)?.paper else { return }
        imageTasks[id]?.cancel()
        let directory = directory(for: entry)
        if delay == 0, selectedID == id { reader.setImagesComing(true) }
        imageTasks[id] = Task {
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
                if Task.isCancelled { return }
                if selectedID == id { reader.setImagesComing(true) }
            }
            let outcome: Result<ArxivHTMLImporter.MissingImages, Error>
            do { outcome = .success(try await ArxivHTMLImporter().fetchMissingImages(of: paper, in: directory)) } catch { outcome = .failure(error) }
            // Pressed again, or the paper was deleted, in the meantime.
            if Task.isCancelled { return }
            imageTasks[id] = nil
            rememberImagesAsked(id)
            if selectedID == id { reader.setImagesComing(false) }
            switch outcome {
            case .success(let r):
                if !r.failed.isEmpty { logMissingImages(id, r.failed) }
                if !r.fetched.isEmpty { saveLateFigures(r.fetched, of: id, paper: paper, from: directory) }
                guard asked else { return }
                let left = r.failed.count + r.changed.count
                if left == 0 { flash(L("Got \(r.fetched.count, "figure")")) }
                else if r.failed.isEmpty { flash(L("arXiv has a newer version of this paper, so \(left, "figure") could not be found")) }
                else { flash(L("Couldn't get \(left, "figure") (\(r.failed[0].reason))")) }
            case .failure(let error):
                failureLog.add(L("Figure download failed"), paper.title.text, error.localizedDescription)
                if asked { flash(L("Couldn't get the figures: \(error.localizedDescription)")) }
            }
        }
    }

    func logMissingImages(_ id: String, _ failed: [ImageFetcher.Failure]) {
        let reasons = Dictionary(grouping: failed, by: \.reason).map { L("\($0.key): \($0.value.count)") }.sorted().joined(separator: ", ")
        failureLog.add(L("Figure download failed"), entry(id)?.title ?? id, reasons, failed[0].url.absoluteString)
    }

    // MARK: Once a day

    private static let askedKey = "imagesAskedAt"

    private func askedForImagesToday(_ id: String) -> Bool {
        guard let at = (AppSettings.defaults.dictionary(forKey: Self.askedKey) as? [String: Date])?[id] else { return false }
        return Date().timeIntervalSince(at) < 20 * 3600
    }

    private func rememberImagesAsked(_ id: String) {
        var all = AppSettings.defaults.dictionary(forKey: Self.askedKey) as? [String: Date] ?? [:]
        all[id] = Date()
        AppSettings.defaults.set(all, forKey: Self.askedKey)
    }
}
