import AppKit
import AVFoundation
import WebKit

public enum FilmError: LocalizedError, Equatable {
    case page(String), encoder(String), script(String)
    public var errorDescription: String? {
        switch self {
        case .page(let why): return L("Couldn't draw the video: \(why)")
        case .encoder(let why): return L("Couldn't write the video file: \(why)")
        case .script(let why): return L("Couldn't finish the script: \(why)")
        }
    }
}

/// Draws a storyboard with film.html, out of sight, and writes it with its sound as one video file. The page shows any
/// moment it is asked for (`Film.seek`), so several copies of it draw the frames in turn.
@MainActor
public final class FilmRenderer {
    public nonisolated static let width = 1920, height = 1080, rate = 60
    private static let copies = 4

    /// What the page needs of the paper.
    public struct Subject {
        /// Only its figures count here (`PaperDocument.figuresOnly`, `pictures(of:)`).
        public var figures: PaperDocument
        /// Folder the figures' paths start from.
        public var base: URL
        public var title: String
        /// "Ashish Vaswani 외 7명 · 2017 · arXiv 1706.03762", or the site of a web page.
        public var by: String
        /// "논문의", "글의"
        public var of: String

        public init(paper: Paper, figures: PaperDocument, base: URL) {
            self.figures = figures; self.base = base
            // Some old papers came without a title and carry their number instead.
            title = paper.title.text == paper.arxivId ? "" : PaperText.plain(paper.title.text, inlineMath: paper.inlineMath)
            of = FilmKorean.of(paper.source)
            let names = paper.authors, site = paper.source == .web ? paper.meta.sourceURL.flatMap { URL(string: $0)?.host()?.replacing(#/^www\./#, with: "") } : nil
            by = [names.isEmpty ? nil : names[0] + (names.count > 1 ? FilmKorean.others(names.count - 1) : ""),
                  paper.meta.published.map { String($0.prefix(4)) }, paper.arxivId.map { "arXiv \($0)" }, site].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// Where film.html is, and the folder the pages may read (it holds the page and the figures).
    private let reader: URL, root: URL
    private var pages: [Page] = []

    public init(reader: URL, root: URL) { self.reader = reader; self.root = root }

    // MARK: One copy of the page

    private final class Page: NSObject, WKNavigationDelegate {
        let view: WKWebView
        private let window: NSWindow
        private var loaded: CheckedContinuation<Void, Error>?

        override init() {
            // The view is as many points wide as give 1920 dots on this screen, whatever its scale is.
            let probe = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: true)
            probe.isReleasedWhenClosed = false
            let scale = max(1, probe.backingScaleFactor)
            let frame = CGRect(x: 0, y: 0, width: CGFloat(FilmRenderer.width) / scale, height: CGFloat(FilmRenderer.height) / scale)
            view = WKWebView(frame: frame, configuration: WKWebViewConfiguration())
            window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            super.init()
            view.navigationDelegate = self
        }

        func load(_ page: URL, reading root: URL) async throws {
            try await withCheckedThrowingContinuation { c in
                loaded = c
                view.loadFileURL(page, allowingReadAccessTo: root)
            }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?.resume(); loaded = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loaded?.resume(throwing: error); loaded = nil }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loaded?.resume(throwing: error); loaded = nil }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loaded?.resume(throwing: FilmError.page(L("The web view shut down"))); loaded = nil }

        func picture(of rect: CGRect? = nil, width: CGFloat? = nil) async throws -> CGImage {
            let how = WKSnapshotConfiguration()
            how.afterScreenUpdates = true
            if let rect { how.rect = rect }
            if let width { how.snapshotWidth = NSNumber(value: Double(width)) }
            let image = try await view.takeSnapshot(configuration: how)
            guard let out = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw FilmError.page(L("The picture was blank")) }
            return out
        }

        func frame(at t: Double) async throws -> CGImage {
            _ = try await view.evaluateJavaScript("Film.seek(\(t))")
            return try await picture()
        }
        /// nil: it looks like the last frame of this page.
        func next(at t: Double) async throws -> CGImage? {
            try await view.evaluateJavaScript("Film.seek(\(t))") as? Bool == false && t > 0.2 ? nil : try await picture()
        }
    }

    private struct Input: Encodable {
        struct About: Encodable { var title: String; var by: String; var of: String }
        var storyboard: Storyboard?
        var timing: FilmTiming?
        var paper: PaperDocument
        var basePath: String
        var about: About
    }

    /// Opens a page with the paper's figures and the storyboard on it; answers what the page could not draw.
    private func open(_ page: Page, _ subject: Subject, _ board: Storyboard?, _ timing: FilmTiming?) async throws -> [Storyboard.Problem] {
        if page.view.url == nil || board == nil { try await page.load(reader.appendingPathComponent("film.html"), reading: root) }
        let input = Input(storyboard: board, timing: timing, paper: subject.figures, basePath: subject.base.absoluteString, about: .init(title: subject.title, by: subject.by, of: subject.of))
        let json = String(decoding: try JSONCoding.encoder.encode(input), as: UTF8.self)
        guard let answer = try await page.view.callAsyncJavaScript("return JSON.stringify(await Film.open(JSON.parse(json)))", arguments: ["json": json], contentWorld: .page) as? String else {
            throw FilmError.page(L("The page did not answer"))
        }
        struct Answer: Decodable { var problems: [Storyboard.Problem] }
        return try JSONDecoder().decode(Answer.self, from: Data(answer.utf8)).problems
    }

    private func page(_ i: Int) -> Page {
        while pages.count <= i { pages.append(Page()) }
        return pages[i]
    }

    // MARK: Before the video

    /// Pictures of the paper's figures for the agent, on white, each as the video will show it. Writes PNG files into `folder`.
    /// More than ten are drawn smaller, so that the agent does not have to read more dots.
    public func pictures(of subject: Subject, into folder: URL, most: Int = 10, longSide: CGFloat = 1100) async throws -> [StoryboardPrompt.Picture] {
        let page = page(0)
        _ = try await open(page, subject, nil, nil)
        struct Item: Decodable { var id: String; var label: String; var width: CGFloat; var height: CGFloat }
        guard let json = try await page.view.evaluateJavaScript("JSON.stringify(Film.figures())") as? String else { return [] }
        let items = try JSONDecoder().decode([Item].self, from: Data(json.utf8))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var out: [StoryboardPrompt.Picture] = []
        let longSide = longSide * min(1, (10 / CGFloat(max(1, min(most, items.count)))).squareRoot())
        let figures = Dictionary(subject.figures.paper.figures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let words = Dictionary(subject.figures.paper.translatableParagraphs().map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        // In the order of the paper.
        for f in subject.figures.paper.figures {
            guard out.count < most, let item = items.first(where: { $0.id == f.id }) else { continue }
            let scale = page.view.window?.backingScaleFactor ?? 1
            let width = (longSide * min(1, item.width / item.height) / scale).rounded(.down)
            guard let size = try await page.view.callAsyncJavaScript("return await Film.show(id, width)", arguments: ["id": item.id, "width": width], contentWorld: .page) as? [Double], size.count == 2 else { continue }
            let old = page.view.frame.size
            page.view.setFrameSize(CGSize(width: max(old.width, size[0]), height: max(old.height, size[1])))
            let image = try await page.picture(of: CGRect(x: 0, y: 0, width: size[0], height: size[1]))
            page.view.setFrameSize(old)
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { continue }
            let file = folder.appendingPathComponent(item.id + ".png")
            try png.write(to: file)
            let caption = figures[f.id]?.caption.map { PaperText.latex($0.text, inlineMath: subject.figures.paper.inlineMath) } ?? ""
            out.append(.init(id: item.id, label: item.label.isEmpty ? nil : item.label, caption: caption, words: words[PagePictureFiles.wordsID(f.id)], file: file))
        }
        return out
    }

    /// What the page cannot draw as it stands: formulas that do not parse, texts that do not fit.
    public func problems(of board: Storyboard, _ subject: Subject) async throws -> [Storyboard.Problem] {
        let guess = board.spoken.map { Double(Storyboard.hangul($0).count) / 5.4 }
        // Chapters are looked at at the same time: each on a page of its own.
        let page = Page()
        try await page.load(reader.appendingPathComponent("film.html"), reading: root)
        return try await open(page, subject, board, FilmTiming(board, seconds: guess))
    }

    /// One picture for each spoken line, near the end of it (checks by eye).
    public func stills(of board: Storyboard, _ subject: Subject, timing: FilmTiming) async throws -> [CGImage] {
        let page = page(0)
        try await page.load(reader.appendingPathComponent("film.html"), reading: root)
        _ = try await open(page, subject, board, timing)
        var out: [CGImage] = []
        for b in timing.scenes.flatMap(\.beats) { out.append(try await page.frame(at: b.start + (b.end - b.start) * 0.86)) }
        return out
    }

    // MARK: The video

    /// Draws every frame and writes the file. `voices`: one sound file for each spoken line.
    public func film(_ board: Storyboard, _ subject: Subject, timing: FilmTiming, voices: [URL], to url: URL, onProgress: @escaping (Double) -> Void) async throws {
        // One after the other, with room for the app in between.
        var copies: [Page] = []
        for i in 0..<Self.copies {
            let p = page(i)
            try await p.load(reader.appendingPathComponent("film.html"), reading: root)
            _ = try await open(p, subject, board, timing)
            copies.append(p)
        }
        let sound = try await Task.detached { try FilmSound(voices: voices, starts: timing.voices, duration: timing.duration) }.value
        let writer = try FilmWriter(url: url, sound: sound)
        let total = Int((timing.duration * Double(Self.rate)).rounded(.up))
        var writing: Task<Void, Error>?
        do {
            for first in stride(from: 0, to: total, by: copies.count) {
                try Task.checkCancellation()
                let frames = Array(first..<min(total, first + copies.count))
                // A frame that looks like the one its page drew before looks like all between them: the picture simply stays.
                let images = try await withThrowingTaskGroup(of: (Int, CGImage?).self) { group in
                    for (p, i) in zip(copies, frames) { group.addTask { @MainActor in (i, try await p.next(at: Double(i) / Double(Self.rate))) } }
                    return try await group.reduce(into: [Int: CGImage]()) { $0[$1.0] = $1.1 }
                }
                // The encoder works on the last frames while the pages draw the next.
                try await writing?.value
                writing = Task.detached { for i in frames { try await writer.add(images[i] ?? nil, frame: i) } }
                if first % 60 < copies.count { onProgress(Double(first) / Double(total)) }
            }
            try await writing?.value
            try await writer.finish(at: timing.duration)
        } catch {
            _ = try? await writing?.value
            writer.cancel()
            throw error
        }
        onProgress(1)
    }

    /// Lets go of the pages (each is a process of its own).
    public func close() { pages = [] }
}

/// The spoken lines at their places on one track: 24 kHz, mono, 16 bit, as narrate.py writes them.
struct FilmSound: Sendable {
    static let rate = 24000
    var samples: [Int16]

    init(voices: [URL], starts: [Double], duration: Double) throws {
        samples = [Int16](repeating: 0, count: Int(duration * Double(Self.rate)))
        for (url, start) in zip(voices, starts) {
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
            guard file.fileFormat.sampleRate == Double(Self.rate), file.fileFormat.channelCount == 1,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw FilmError.encoder(L("Unexpected sound format")) }
            try file.read(into: buffer)
            let from = Int(start * Double(Self.rate)), data = buffer.int16ChannelData![0]
            let count = min(Int(buffer.frameLength), samples.count - from)
            if count > 0 { samples.replaceSubrange(from..<from + count, with: UnsafeBufferPointer(start: data, count: count)) }
        }
    }

    /// `count` samples from `first` on, for the writer.
    func piece(_ first: Int, _ count: Int) throws -> CMSampleBuffer {
        var about = AudioStreamBasicDescription(mSampleRate: Double(Self.rate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?, block: CMBlockBuffer?, out: CMSampleBuffer?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &about, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, let format else { throw FilmError.encoder(L("Couldn't pack the sound")) }
        samples[first..<first + count].withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 2) }
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: CMTimeScale(Self.rate)), packetDescriptions: nil, sampleBufferOut: &out)
        guard let out else { throw FilmError.encoder(L("Couldn't pack the sound")) }
        return out
    }
}

/// H.264 and AAC in an MP4 file.
final class FilmWriter: @unchecked Sendable {
    private let writer: AVAssetWriter, video: AVAssetWriterInput, audio: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let sound: FilmSound
    private var speaking: Task<Void, Error>?
    /// Samples of the sound that are in the file.
    private var spoken = 0
    private var last: (image: CGImage, frame: Int)?
    private static let colours = CGColorSpace(name: CGColorSpace.sRGB)!

    init(url: URL, sound: FilmSound) throws {
        self.sound = sound
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let w = FilmRenderer.width, h = FilmRenderer.height
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel, AVVideoExpectedSourceFrameRateKey: FilmRenderer.rate, AVVideoMaxKeyFrameIntervalKey: FilmRenderer.rate * 2, AVVideoMaxKeyFrameIntervalDurationKey: 2, AVVideoAllowFrameReorderingKey: false],
        ])
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(video)
        writer.add(audio)
        guard writer.startWriting() else { throw FilmError.encoder(writer.error?.localizedDescription ?? L("The encoder did not start")) }
        writer.startSession(atSourceTime: .zero)
        // Sound and pictures go in side by side. The writer holds back whichever is ahead, so one that waits for the other
        // in the same place would wait for ever when no new picture comes for a while.
        speaking = Task.detached { [self] in try await addSound() }
    }

    private func ready(_ input: AVAssetWriterInput, within limit: TimeInterval = .infinity) async throws {
        let asked = Date()
        while !input.isReadyForMoreMediaData {
            if -asked.timeIntervalSinceNow > limit { throw FilmError.encoder(L("The encoder stopped answering (picture at \(String(format: "%.2f", Double(last?.frame ?? 0) / Double(FilmRenderer.rate))) s, sound at \(String(format: "%.2f", Double(spoken) / Double(FilmSound.rate))) s)")) }
            guard writer.status == .writing else { throw FilmError.encoder(writer.error?.localizedDescription ?? L("The encoder stopped")) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    /// nil: the picture stays as it is. It is written again once a second, so that the file can be entered anywhere.
    func add(_ next: CGImage?, frame: Int) async throws {
        guard let image = next ?? (last.flatMap { frame - $0.frame >= FilmRenderer.rate ? $0.image : nil }) else { return }
        last = (image, frame)
        try await ready(video, within: 20)
        var made: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { throw FilmError.encoder(L("Couldn't pack the picture")) }
        CVPixelBufferLockBaseAddress(buffer, [])
        let w = FilmRenderer.width, h = FilmRenderer.height
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: Self.colours,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(FilmRenderer.rate))) else { throw FilmError.encoder(writer.error?.localizedDescription ?? L("Couldn't write the picture")) }
    }

    private func addSound() async throws {
        var from = 0
        while from < sound.samples.count {
            let count = min(FilmSound.rate / 2, sound.samples.count - from)
            try await ready(audio)
            guard audio.append(try sound.piece(from, count)) else { throw FilmError.encoder(writer.error?.localizedDescription ?? L("Couldn't write the sound")) }
            from += count
            spoken = from
        }
        // At once: while more sound could come, the writer takes no picture that lies behind its end.
        audio.markAsFinished()
    }

    /// The last picture stays until `end`.
    func finish(at end: Double) async throws {
        video.markAsFinished()
        try await speaking?.value
        writer.endSession(atSourceTime: CMTime(seconds: end, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw FilmError.encoder(writer.error?.localizedDescription ?? L("Couldn't finish the file")) }
    }

    func cancel() {
        speaking?.cancel()
        if writer.status == .writing { writer.cancelWriting() }
    }
}
