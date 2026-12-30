import Foundation

/// Downloads the figures of a paper. A figure that does not come is asked for again after a pause:
/// arXiv turns requests away when many papers are added at once.
public struct ImageFetcher: Sendable {
    public struct Failure: Hashable, Sendable {
        public var relativePath: String
        public var url: URL
        public var reason: String
    }

    /// Seconds before the second, third and fourth try.
    static let pauses: [Double] = [2, 8, 25]
    /// Downloads at the same time, all papers together.
    static let slots = Slots(6)

    let session: URLSession
    let userAgent: String
    var pauses = Self.pauses

    /// Writes each figure into `directory`; returns the ones that did not come.
    func fetch(_ downloads: [LaTeXMLParser.ImageDownload], into directory: URL) async -> [Failure] {
        await withTaskGroup(of: Failure?.self) { group in
            for d in downloads { group.addTask { await fetch(d, into: directory) } }
            var failed: [Failure] = []
            for await f in group { if let f { failed.append(f) } }
            return failed.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        }
    }

    private func fetch(_ d: LaTeXMLParser.ImageDownload, into directory: URL) async -> Failure? {
        var reason = ""
        for attempt in 0...pauses.count {
            if Task.isCancelled { return Failure(relativePath: d.relativePath, url: d.remoteURL, reason: L("canceled")) }
            await Self.slots.take()
            let outcome = await once(d, into: directory)
            await Self.slots.give()
            switch outcome {
            case .done: return nil
            case .gone(let why): return Failure(relativePath: d.relativePath, url: d.remoteURL, reason: why)
            case .later(let why, let wait):
                reason = why
                if attempt < pauses.count { try? await Task.sleep(for: .seconds(min(120, max(pauses[attempt], wait ?? 0)))) }
            }
        }
        return Failure(relativePath: d.relativePath, url: d.remoteURL, reason: reason)
    }

    private enum Outcome { case done, gone(String), later(String, wait: Double?) }

    private func once(_ d: LaTeXMLParser.ImageDownload, into directory: URL) async -> Outcome {
        var request = URLRequest(url: d.remoteURL, timeoutInterval: 60)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .later(L("no response"), wait: nil) }
            guard http.statusCode == 200 else {
                let why = "HTTP \(http.statusCode)"
                let passing = [403, 408, 425, 429].contains(http.statusCode) || http.statusCode >= 500
                return passing ? .later(why, wait: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)) : .gone(why)
            }
            // A page in place of the picture: "too many requests", a sign-in, a browser check.
            if data.isEmpty || http.mimeType == "text/html" { return .later(L("a web page came instead of a figure"), wait: nil) }
            let target = directory.appendingPathComponent(d.relativePath)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            return .done
        } catch let error as URLError {
            return .later(error.localizedDescription, wait: nil)
        } catch {
            return .gone(error.localizedDescription)
        }
    }

    /// Lets a fixed number through at a time, in the order they came.
    actor Slots {
        private var free: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(_ count: Int) { free = count }

        func take() async {
            if free > 0 { free -= 1; return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func give() {
            if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
        }
    }
}

public extension Paper {
    /// Every figure of the paper, in reading order.
    var figures: [Figure] {
        sections.flatMap { $0.blocks }.compactMap { if case .figure(let f) = $0 { return f } else { return nil } }
    }

    /// Figure files the paper names but its folder does not have.
    func missingImages(in directory: URL) -> [String] {
        figures.flatMap { f in f.images.filter { f.svg?[$0] == nil } }
            .filter { !FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
    }
}
