import AVFoundation
import AVKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import PaperLensCore

/// Summary videos in the app. One is made at a time (`FilmMaker`). They live in the right panel, next to the text.
/// The large view puts the same video over the window.
@MainActor
final class FilmModel: ObservableObject {
    struct Job: Equatable {
        var paper: String
        var title: String
        var step: FilmMaker.Step = .looking
    }
    struct Trouble: Equatable {
        var text: String
        /// To be typed in Terminal.
        var command: String?
        var account: CLIAccount?

        init(_ failure: Error, account: CLIAccount? = nil) {
            let voice = failure as? Narrator.Failure
            text = voice?.reason ?? failure.localizedDescription
            command = voice?.command
            self.account = account
        }
    }
    /// The sample of a voice: being made (`step`) or playing.
    struct Sample: Equatable { var voice: String; var step: Narrator.Step?; var playing = false }

    @Published fileprivate(set) var sample: Sample?
    @Published fileprivate(set) var sampleTrouble: Trouble?
    fileprivate var sampleTask: Task<Void, Never>?
    var speaker: AVAudioPlayer?

    @Published fileprivate(set) var job: Job?
    @Published fileprivate(set) var trouble: [String: Trouble] = [:]
    /// Papers that have a video, as far as they were looked at.
    @Published fileprivate(set) var made: Set<String> = []
    /// Finished while nobody was looking, and not watched yet.
    @Published fileprivate(set) var fresh: Set<String> = []
    /// The video in the player.
    @Published fileprivate(set) var paper: String?
    @Published fileprivate(set) var film: SummaryFilm?
    /// Over the whole window.
    @Published private(set) var isLarge = false
    /// The choices are open for a paper that has a video already.
    @Published var remaking: String?

    let player = AVPlayer()
    fileprivate var task: Task<Void, Never>?
    private var keys: Any?

    func show(_ trouble: Trouble, for paper: String) { self.trouble[paper] = trouble }

    /// Puts a paper's video into the player; the one that is there already goes on.
    fileprivate func load(_ paper: String, _ film: SummaryFilm, _ file: URL) {
        made.insert(paper)
        guard self.paper != paper || self.film?.madeAt != film.madeAt else { return }
        self.paper = paper
        self.film = film
        player.replaceCurrentItem(with: AVPlayerItem(url: file))
    }

    fileprivate func unload() {
        enlarge(false)
        player.pause()
        player.replaceCurrentItem(with: nil)
        paper = nil
        film = nil
    }

    fileprivate func stopSample() {
        sampleTask?.cancel()
        sampleTask = nil
        speaker?.stop()
        speaker = nil
        sample = nil
        sampleTrouble = nil
    }

    fileprivate func play(sample file: URL, of voice: String) {
        do {
            let p = try AVAudioPlayer(contentsOf: file)
            speaker = p
            sample = .init(voice: voice, step: nil, playing: true)
            p.play()
            sampleTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(p.duration + 0.2))
                if !Task.isCancelled { self?.sample = nil; self?.speaker = nil }
            }
        } catch { sampleTrouble = .init(error); sample = nil }
    }

    /// Ends the work, also the tools it started.
    func cancel() {
        task?.cancel()
        task = nil
        job = nil
    }

    /// The paper is gone.
    func forget(_ paper: String) {
        if job?.paper == paper { cancel() }
        if self.paper == paper { unload() }
        made.remove(paper)
        fresh.remove(paper)
        trouble[paper] = nil
    }

    func enlarge(_ on: Bool) {
        guard on != isLarge else { return }
        isLarge = on
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        guard on else { return }
        // esc goes back, the space bar and the arrows work wherever the keyboard is.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window == nil || event.window !== AppStore.shared.settingsWindow.window, event.window?.attachedSheet == nil, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return event }
                switch event.keyCode {
                case 53: self.enlarge(false)
                case 49: if self.player.timeControlStatus == .paused { self.player.play() } else { self.player.pause() }
                case 123: self.player.seek(to: self.player.currentTime() - CMTime(seconds: 5, preferredTimescale: 600))
                case 124: self.player.seek(to: self.player.currentTime() + CMTime(seconds: 5, preferredTimescale: 600))
                default: return event
                }
                return nil
            }
        }
    }
}

extension FilmMaker.Step {
    /// About how much of the whole is done, by the time each part takes.
    var share: Double {
        switch self {
        case .looking: return 0.01
        case .planning: return 0.05
        case .writing(let n, let of): return 0.14 + 0.24 * Double(n) / Double(max(1, of))
        case .correcting: return 0.34
        case .reviewing: return 0.37
        case .voice(.installing), .voice(.downloading), .voice(.loading): return 0.39
        case .voice(.speaking(let n, let of)): return 0.4 + 0.38 * Double(n) / Double(max(1, of))
        case .drawing(let p): return 0.78 + 0.22 * p
        }
    }
}

// MARK: - The work

extension AppStore {
    /// The videos are Korean, so they are offered to someone who reads translations in Korean.
    var showsFilm: Bool { settings.language == .ko }
    var filmVoice: NarrationVoice { NarrationVoice.named(settings.filmVoice) }
    private func narrator(_ voice: NarrationVoice) -> Narrator { Narrator(directory: rootDirectory.appendingPathComponent("voice", isDirectory: true), voice: voice) }
    /// What has to be downloaded before this voice can be used; nil: nothing.
    func needs(of voice: NarrationVoice) -> String? {
        let n = narrator(voice), model = L("the voice model (about \(String(format: "%.1f", voice.download)) GB)")
        switch (n.isInstalled, n.hasModel) {
        case (true, true): return nil
        case (false, true): return L("the voice tools (about 0.5 GB)")
        case (true, false): return model
        case (false, false): return L("\(L("the voice tools (about 0.5 GB)")) and \(model)")
        }
    }

    /// Lets the person hear a voice before a video is made with it. The sample is made once and kept.
    func playSample(of voice: NarrationVoice) {
        films.stopSample()
        guard films.job == nil else { return }
        let kept = rootDirectory.appendingPathComponent("voice/samples/\(voice.id).wav")
        if FileManager.default.fileExists(atPath: kept.path) { films.play(sample: kept, of: voice.id); return }
        films.sample = .init(voice: voice.id, step: .loading)
        let narrator = narrator(voice), work = rootDirectory.appendingPathComponent("video-work/sample-\(UUID().uuidString)", isDirectory: true)
        films.sampleTask = Task { [weak self] in
            defer { try? FileManager.default.removeItem(at: work) }
            do {
                let read = try await narrator.read([StoryboardPrompt.sampleLine], into: work) { step in
                    Task { @MainActor in if self?.films.sample?.voice == voice.id { self?.films.sample?.step = step } }
                }
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: kept)
                try FileManager.default.copyItem(at: read[0].file, to: kept)
                self?.films.play(sample: kept, of: voice.id)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self?.films.sample = nil
                self?.films.sampleTrouble = .init(error)
            }
        }
    }

    func stopSample() { films.stopSample() }

    /// The button of the bar: the video of the selected paper in the panel, and away again.
    func toggleFilm() {
        guard selectedID != nil else { return }
        if panelVisible, panel.tab == .film { panelVisible = false; return }
        panel.tab = .film
        panelVisible = true
        lookForFilm()
        if films.film != nil, films.paper == selectedID, films.fresh.contains(selectedID ?? "") { films.player.play() }
    }

    /// Another paper was opened, or the panel: its video goes into the player.
    func lookForFilm() {
        if films.remaking != selectedID { films.remaking = nil }
        guard let id = selectedID, let entry = entry(id) else { films.unload(); return }
        if let film = SummaryFilm.load(from: directory(for: entry)) { films.load(id, film, SummaryFilm.file(in: directory(for: entry))) }
        else if films.paper != nil { films.unload() }
    }

    /// Who writes the scripts. Antigravity is not offered: it cannot be shown pictures.
    var filmAgent: AskAgent {
        if let a = AskAgent(rawValue: settings.filmAgent), a != .antigravity { return a }
        return askAgent != .antigravity ? askAgent : engineAccount == .gpt ? .codex : .claude
    }

    func makeFilm(_ id: String) {
        guard films.job == nil, let entry = entry(id), let doc = document(for: id), let readerDirectory else { return }
        let agent = filmAgent, model = agent == .codex ? settings.filmCodexModel : settings.filmClaudeModel, effort = agent == .codex ? settings.filmCodexEffort : settings.filmClaudeEffort
        // Codex runs without the user's config, so its default model has to be passed along.
        let options = AskOptions(model: !model.isEmpty ? model : agent == .codex ? ModelCatalog.codexDefaultModel() : nil,
                                 effort: effort.isEmpty ? nil : modelLists[agent.account].map { $0.effort(effort, model: model) } ?? effort,
                                 executable: settings.cliPath(agent.account), timeout: 1800)
        accounts.refused.remove(agent.account)
        films.trouble[id] = nil
        films.remaking = nil
        films.stopSample()
        films.player.pause()
        let length = FilmLength(rawValue: AppSettings.defaults.string(forKey: "paperlens.filmLength") ?? "") ?? .full
        films.job = .init(paper: id, title: entry.title)
        let folder = directory(for: entry), maker = FilmMaker(library: rootDirectory, reader: readerDirectory, root: rootDirectory), voice = filmVoice
        films.task = Task { [weak self] in
            var film: SummaryFilm?, failure: Error?
            do {
                guard let figures = try await self?.filmFigures(id, doc, folder) else { return }
                film = try await maker.make(doc, figures: figures, into: folder, length: length, voice: voice, agent: agent, options: options) { step in
                    Task { @MainActor in if self?.films.job?.paper == id { self?.films.job?.step = step } }
                }
            } catch { failure = error }
            // Stopped by the person, who has moved on already.
            guard let self, !Task.isCancelled else { return }
            self.films.job = nil
            self.films.task = nil
            let watching = self.selectedID == id && self.panelVisible && self.panel.tab == .film
            if let film {
                self.films.made.insert(id)
                if self.films.paper == id { self.films.unload() }
                if watching { self.films.load(id, film, SummaryFilm.file(in: folder)); self.films.player.play() } else {
                    self.films.fresh.insert(id)
                    self.flash(L("The video is ready: \(entry.title)"))
                }
            } else if let failure {
                self.failureLog.add(L("Video failed"), entry.title, failure.localizedDescription)
                let trouble = FilmModel.Trouble(failure, account: self.noteMissingLogin(failure, account: agent.account) ? agent.account : nil)
                self.films.show(trouble, for: id)
                if !watching { self.flash(L("Couldn't make the video: \(trouble.text)")) }
            }
        }
    }

    /// The figures of a paper as files: its own, taken from the web page, or cut out of the PDF when the paper keeps its layout.
    private func filmFigures(_ id: String, _ doc: PaperDocument, _ folder: URL) async throws -> (document: PaperDocument, base: URL) {
        if doc.paper.source == .web, let page = doc.paper.meta.sourceURL.flatMap(URL.init(string:)) {
            let taken = try pictureFolder()
            do { return (try await PagePictureFiles.take(from: page, paper: doc, into: taken), taken) } catch {
                // The text alone still makes a video.
                try Task.checkCancellation()
                failureLog.add(L("Figures left out of the video"), doc.paper.title.text, error.localizedDescription)
                return (doc.figuresOnly(in: folder), folder)
            }
        }
        guard hasLayout(id), let layout = layoutModel(for: id), let pdf = doc.paper.meta.pdfPath.map(folder.appendingPathComponent) else { return (doc.figuresOnly(in: folder), folder) }
        let cut = try pictureFolder()
        let found = await Task.detached { () -> [LayoutFigure] in
            guard let file = PDFDocument(url: pdf) else { return [] }
            return LayoutFigures.find(in: layout, pdf: file).filter { (try? LayoutFigures.cut($0, from: file, to: cut.appendingPathComponent($0.path))) != nil }
        }.value
        return (doc.pictures(of: found), cut)
    }

    fileprivate func saveFilm(_ id: String) {
        guard let entry = entry(id), let window = NSApp.keyWindow else { return }
        let file = SummaryFilm.file(in: directory(for: entry)), panel = NSSavePanel()
        panel.nameFieldStringValue = String(entry.title.replacingOccurrences(of: "[/:\\n]", with: " ", options: .regularExpression).prefix(80)) + " - \(L("summary")).mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            do {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                try FileManager.default.copyItem(at: file, to: url)
            } catch { MainActor.assumeIsolated { self?.flash(L("Couldn't save the video: \(error.localizedDescription)")) } }
        }
    }

    fileprivate func revealFilm(_ id: String) {
        guard let entry = entry(id) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([SummaryFilm.file(in: directory(for: entry))])
    }
}

// MARK: - The button

struct FilmButton: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var films: FilmModel

    var body: some View {
        let id = store.selectedID, making = films.job != nil && films.job?.paper == id
        let has = id.map { films.made.contains($0) } ?? false, fresh = id.map { films.fresh.contains($0) } ?? false
        Button { store.toggleFilm() } label: {
            if making, let job = films.job {
                Circle().stroke(PL.track, lineWidth: 2.5)
                    .overlay { Circle().trim(from: 0, to: job.step.share).stroke(PL.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)) }
                    .frame(width: 15, height: 15)
                    .animation(.easeOut(duration: 0.4), value: job.step.share)
                    .accessibilityLabel(L("Making the video"))
            } else {
                Label(L("Summary video"), systemImage: has ? "play.rectangle.fill" : "play.rectangle").foregroundStyle(fresh ? PL.accent : PL.text2)
            }
        }
        .buttonStyle(IconStyle(on: store.panelVisible && store.panelShowsFilm))
        .disabled(id == nil || store.selectedEntry?.status == .importing)
        .help(making ? L("Making the video") : L("Summary video"))
        .onChange(of: id, initial: true) { store.lookForFilm() }
    }
}

// MARK: - In the panel

struct FilmPanel: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var films: FilmModel
    @AppStorage("paperlens.filmLength", store: AppSettings.defaults) private var length = FilmLength.full.rawValue

    var body: some View {
        let id = store.selectedID
        Group {
            if let id, let job = films.job, job.paper == id { scrolled { FilmProgress(job: job, films: films) } }
            else if let id, films.remaking == id { scrolled { intro(id) } }
            else if let id, films.paper == id, let film = films.film { FilmWatch(films: films, paper: id, film: film) }
            else if let id, let trouble = films.trouble[id] { scrolled { failed(id, trouble) } }
            else if let id { scrolled { intro(id) } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { store.lookForFilm(); if let id { films.fresh.remove(id) } }
    }

    private static func about(_ length: String) -> String {
        switch FilmLength(rawValue: length) ?? .full {
        case .brief: return L("What was done and how it came out.")
        case .full: return L("The method, followed through its formulas and a worked example.")
        case .deep: return L("Derivations, design reasons, the experiments' settings and limits.")
        }
    }

    private func scrolled(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView { content().frame(maxWidth: .infinity, alignment: .leading).padding(18).card().padding(.leading, 18).padding(.trailing, 16).padding(.top, 4) }
    }

    private func intro(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(films.remaking == id ? L("Make the video again") : L("A video that explains this paper")).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(PL.text)
            Text(L("It reads the text and the figures, then explains the idea, the formulas and the results step by step, in Korean. The voice is made on this Mac."))
            // A menu where the three do not fit next to each other.
            ViewThatFits(in: .horizontal) { lengths.pickerStyle(.segmented); lengths.pickerStyle(.menu) }
            Text(FilmPanel.about(length))
            FilmWriterChoice()
            FilmVoiceChoice(films: films)
            if let other = films.job {
                Text(L("Busy with the video of another paper: \(other.title)")).foregroundStyle(PL.warn)
                Bar(value: other.step.share, label: L("Progress of the other paper's video"))
            } else {
                HStack(spacing: 8) {
                    Button { store.makeFilm(id) } label: { Text(films.remaking == id ? L("Make it again") : L("Make the video")).padding(.horizontal, 16) }.buttonStyle(GlossyStyle(height: 32)).fixedSize()
                    if films.remaking == id { Button(L("Cancel")) { films.remaking = nil }.buttonStyle(PlainCardStyle(height: 32)) }
                }
                .padding(.top, 3)
                if films.remaking == id { Text(L("The current video stays until the new one is ready.")).foregroundStyle(PL.subtle) }
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(PL.muted).lineSpacing(3)
    }

    private var lengths: some View {
        Picker(L("Length"), selection: $length) {
            Text(L("Short, ~4 min")).tag(FilmLength.brief.rawValue)
            Text(L("Detailed, ~10 min")).tag(FilmLength.full.rawValue)
            Text(L("In depth, ~16 min")).tag(FilmLength.deep.rawValue)
        }
        .labelsHidden()
    }

    private func failed(_ id: String, _ trouble: FilmModel.Trouble) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(L("The video could not be made")).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(PL.text)
            Text(trouble.text).textSelection(.enabled)
            if let command = trouble.command { CommandRow(command: command) }
            HStack(spacing: 8) {
                if let account = trouble.account { Button(L("Sign in to \(account.displayName)")) { store.openAccounts(signIn: account) }.buttonStyle(PlainCardStyle(height: 30)) }
                Button(L("Try again")) { store.makeFilm(id) }.buttonStyle(PlainCardStyle(height: 30)).disabled(films.job != nil)
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(PL.muted).lineSpacing(3)
    }
}

/// A command for Terminal, with a button that copies it and nothing else.
private struct CommandRow: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(PL.text).textSelection(.enabled).lineLimit(1)
            Spacer(minLength: 0)
            Button {
                FigureViewer.clipboard.clearContents()
                FigureViewer.clipboard.setString(command, forType: .string)
                copied = true
            } label: {
                Label(copied ? L("Copied") : L("Copy"), systemImage: copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PlainCardStyle(height: 27))
            .accessibilityLabel(L("Copy the command"))
        }
        .padding(.leading, 12).padding(.trailing, 5).frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(PL.pill))
        .task(id: copied) {
            guard copied, (try? await Task.sleep(for: .seconds(1.6))) != nil else { return }
            copied = false
        }
    }
}

private extension Narrator.Step {
    /// What the voice is busy with.
    var label: String {
        switch self {
        case .installing: return L("Installing the voice tools (once)")
        case .downloading(let done, let all): return L("Downloading the voice model, \(String(format: "%.1f", done / 1e9)) of \(String(format: "%.1f", all / 1e9)) GB (once)")
        case .loading: return L("Opening the voice model")
        case .speaking: return L("Reading")
        }
    }
}

/// Who reads, with a sample to hear.
private struct FilmVoiceChoice: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var films: FilmModel

    var body: some View {
        let voice = store.filmVoice, sample = films.sample?.voice == voice.id ? films.sample : nil
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Narrator voice")).foregroundStyle(PL.text2)
            Picker(L("Voice"), selection: Binding(get: { voice.id }, set: { store.stopSample(); store.settings.filmVoice = $0 })) {
                ForEach(NarrationVoice.all) { Text($0.title).tag($0.id) }
            }
            .labelsHidden()
            Text(voice.about + (store.needs(of: voice).map { " " + L("The first time, it downloads \($0).") } ?? "")).foregroundStyle(PL.subtle)
            HStack(spacing: 9) {
                Button { sample == nil ? store.playSample(of: voice) : store.stopSample() } label: {
                    Label(sample == nil ? (store.needs(of: voice) == nil ? L("Listen") : L("Download and listen")) : L("Stop playing"), systemImage: sample == nil ? "play.fill" : "stop.fill")
                }
                .buttonStyle(PlainCardStyle(height: 27))
                .disabled(films.job != nil)
                if let sample, !sample.playing { ProgressView().controlSize(.mini); Text(sample.step?.label ?? "").monospacedDigit() }
            }
            if let trouble = films.sampleTrouble {
                Text(trouble.text).foregroundStyle(PL.warn).textSelection(.enabled)
                if let command = trouble.command { CommandRow(command: command) }
            }
        }
    }
}

/// Which tool writes the script, with which model, and how hard it thinks. The names come from the tools.
private struct FilmWriterChoice: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let agent = store.filmAgent, codex = agent == .codex, list = store.modelLists[agent.account]
        let model = codex ? $store.settings.filmCodexModel : $store.settings.filmClaudeModel, effort = codex ? $store.settings.filmCodexEffort : $store.settings.filmClaudeEffort
        let sections = ModelSection.byName(list, chosen: model.wrappedValue, tool: agent.displayName)
        let efforts = EffortNames.withDefault(list, model: model.wrappedValue, chosen: effort.wrappedValue, tool: agent.displayName)
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Model that writes the script")).foregroundStyle(PL.text2)
            HStack(spacing: 6) {
                ForEach([AskAgent.claude, .codex]) { a in
                    Button { store.settings.filmAgent = a.rawValue; store.refreshModels() } label: {
                        HStack(spacing: 6) { AgentLogo(agent: a, size: 13); Text(a.displayName) }
                    }
                    .buttonStyle(FilmChipStyle(on: a == agent))
                    .accessibilityAddTraits(a == agent ? .isSelected : [])
                }
            }
            let menus = Group {
                ChoiceMenu(value: sections.flatMap(\.items).first { $0.id == model.wrappedValue }?.label ?? model.wrappedValue, width: 220) {
                    Picker(L("Model"), selection: model) {
                        ForEach(sections) { section in
                            if let title = section.title { Section(title) { ForEach(section.items) { Text($0.label).tag($0.id) } } }
                            else { ForEach(section.items) { Text($0.label).tag($0.id) } }
                        }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                .accessibilityLabel(L("Model"))
                if !efforts.isEmpty {
                    ChoiceMenu(value: efforts.first { $0.value == effort.wrappedValue }?.title ?? effort.wrappedValue, width: 130) {
                        Picker("Effort", selection: effort) { ForEach(efforts, id: \.value) { Text($0.title).tag($0.value) } }
                            .pickerStyle(.inline).labelsHidden()
                    }
                    .accessibilityLabel("Effort")
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { menus }
                VStack(alignment: .leading, spacing: 8) { menus }
            }
        }
        .onAppear { store.refreshModels() }
    }
}

private struct FilmChipStyle: ButtonStyle {
    let on: Bool
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .font(.system(size: 12.5, weight: on ? .semibold : .regular)).foregroundStyle(on ? PL.text : PL.muted)
            .padding(.horizontal, 11).frame(height: 29)
            .background(shape.fill(on ? PL.pill : .clear)).overlay(shape.strokeBorder(on ? PL.line : .clear))
            .contentShape(shape)
    }
}

/// The three parts of the work and where it stands.
private struct FilmProgress: View {
    let job: FilmModel.Job
    let films: FilmModel

    private enum Part: Int { case script, voice, picture }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Making the video")).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(PL.text)
            VStack(alignment: .leading, spacing: 9) {
                row(.script, L("Script"), script)
                row(.voice, L("Speech"), voice)
                row(.picture, L("Pictures"), picture)
            }
            Bar(value: job.step.share, height: 4, label: L("Progress of the video")).animation(.easeOut(duration: 0.4), value: job.step.share)
            Text(L("Go on reading. It is made also with the panel closed or another paper open.")).foregroundStyle(PL.subtle)
            Button(L("Stop making it")) { films.cancel() }.buttonStyle(PlainCardStyle(height: 28))
        }
        .font(.system(size: 12.5)).foregroundStyle(PL.muted)
    }

    private var now: Part {
        switch job.step { case .looking, .planning, .writing, .correcting, .reviewing: return .script; case .voice: return .voice; case .drawing: return .picture }
    }
    private var script: String {
        switch job.step {
        case .looking: return L("Collecting the figures")
        case .planning: return L("Reading and planning")
        case .writing(let n, let of): return L("Writing the chapters, \(n) of \(of)")
        case .correcting: return L("Checking numbers and formulas")
        case .reviewing: return L("Reading it through once more")
        default: return ""
        }
    }
    private var voice: String {
        guard case .voice(let step) = job.step else { return "" }
        if case .speaking(let n, let of) = step { return n < of ? L("Line \(n) of \(of)") : L("Checking the pronunciation") }
        return step.label
    }
    private var picture: String {
        if case .drawing(let p) = job.step { return "\(Int(p * 100))%" }
        return ""
    }

    private func row(_ part: Part, _ name: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Group {
                if part.rawValue < now.rawValue { Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(PL.good) }
                else if part == now { ProgressView().controlSize(.mini) }
                else { Circle().fill(PL.track).frame(width: 6, height: 6) }
            }
            .frame(width: 16)
            Text(name).fontWeight(part == now ? .semibold : .regular).foregroundStyle(part.rawValue > now.rawValue ? PL.subtle : PL.text)
            Text(detail).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The video and what can be done with it.
private struct FilmWatch: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var films: FilmModel
    let paper: String
    let film: SummaryFilm

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if films.isLarge { Rectangle().fill(PL.hover).overlay { Text(L("Shown large")).font(.system(size: 12)).foregroundStyle(PL.subtle) } } else { FilmPlayer(player: films.player) }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PL.line))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { buttons; Spacer(minLength: 6); origin }
                VStack(alignment: .leading, spacing: 8) { HStack(spacing: 6) { buttons }; origin }
            }
            .padding(.vertical, 10)
            Spacer(minLength: 0)
        }
        .padding(.leading, 18).padding(.trailing, 16).padding(.top, 4)
    }

    private var buttons: some View {
        Group {
            Button(L("Watch large")) { films.enlarge(true) }
            Button(L("Save a copy")) { store.saveFilm(paper) }.help(L("Save the video file somewhere else"))
            Menu {
                Button(L("Make it again...")) { films.player.pause(); films.remaking = paper }.disabled(films.job != nil)
                Button(L("Show in Finder")) { store.revealFilm(paper) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).menuIndicator(.hidden)
        }
        .buttonStyle(PlainCardStyle(height: 28)).fixedSize()
    }

    private var origin: some View {
        Text(L("Explained by AI")).font(.system(size: 11)).foregroundStyle(PL.subtle).fixedSize()
            .help(L("Script: \(film.model.map(ModelCatalog.readableName) ?? film.agent). Voice: \(film.voice). It may differ from the paper."))
    }
}

private struct FilmPlayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = true
        v.allowsPictureInPicturePlayback = true
        return v
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

// MARK: - Large, over the window

struct FilmOverlay: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var films: FilmModel
    let fullScreen: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            if films.isLarge {
                ZStack(alignment: .top) {
                    DarkGround()
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Text(films.paper.flatMap { store.entry($0)?.title } ?? "").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading).overlay(WindowDragArea())
                            Button { films.enlarge(false) } label: { Label(L("Beside the text"), systemImage: "sidebar.right").labelStyle(.titleAndIcon).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.88)).padding(.horizontal, 12).frame(height: 30).background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.12))) }
                                .buttonStyle(PressStyle()).help(L("Beside the text") + " (esc)")
                        }
                        .padding(.leading, fullScreen ? 24 : 98).padding(.trailing, 14).frame(height: 50)
                        FilmPlayer(player: films.player)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
                            .padding(.horizontal, 36).padding(.top, 6).padding(.bottom, 28)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .environment(\.colorScheme, .dark)
                .transition(.opacity)
            }
        }
        .animation(still ? nil : .easeOut(duration: 0.16), value: films.isLarge)
    }
}
