import AppKit
import AVFoundation
import Observation
import UniformTypeIdentifiers

@Observable final class AppModel {
    enum Phase: Equatable { case empty, recording, ready, splitting, done }

    private(set) var phase: Phase = .empty
    /// The audio to split. Nil for a saved project whose original file is gone.
    private(set) var source: URL?
    private(set) var title = ""
    private(set) var duration: Double = 0
    private(set) var options: [SplitOption] = []
    var choice: String = UserDefaults.standard.string(forKey: "choice") ?? "demucs6" {
        didSet { UserDefaults.standard.set(choice, forKey: "choice") }
    }
    var option: SplitOption? { options.first { $0.id == choice } }
    /// The overlap picked for each option, by its id, where it isn't the option's own.
    private var overlaps = UserDefaults.standard.dictionary(forKey: "overlaps") as? [String: Double] ?? [:] {
        didSet { UserDefaults.standard.set(overlaps, forKey: "overlaps") }
    }
    /// How much each window overlaps the next with the chosen option.
    var overlap: Double {
        get { overlaps[choice] ?? option?.overlap ?? 0.25 }
        set { overlaps[choice] = newValue == option?.overlap ? nil : newValue }
    }
    /// Whether to bring the song's loudest moment to just under full level before splitting.
    var normalizes = UserDefaults.standard.bool(forKey: "normalize") {
        didSet { UserDefaults.standard.set(normalizes, forKey: "normalize") }
    }
    /// The overlap to go back to when Maximum is turned off.
    @ObservationIgnored private var beforeMaximum: [String: Double] = [:]
    private(set) var stems: [Stem] = []
    /// The saved project on screen, once there is one. Its mix is written back as it changes.
    private(set) var current: Project?
    var showsQuiet = false
    /// The tracks picked in the mixer, by stem name.
    var selected: Set<String> = []
    private(set) var isBouncing = false
    private(set) var isSaving = false
    /// Finished splits kept in the library, newest first.
    private(set) var splits: [Project] = []
    /// The .stem files saved or opened on this Mac, newest first.
    private(set) var files: [Project] = []
    var projects: [Project] { files + splits }
    private(set) var problem: String?
    /// Something worth saying that isn't a failure.
    private(set) var notice: String?

    /// The welcome screen and its downloads.
    let setup = Setup()
    /// Ready to work: the engine is there and the welcome screen is out of the way.
    var engineReady: Bool { !setup.isShown }

    // While splitting.
    private(set) var progress: Double = 0
    private(set) var secondsLeft: Double?
    private(set) var status = ""

    // While recording.
    private(set) var recordedSeconds: Double = 0
    /// The loudness of the last few seconds, oldest first, ten a second.
    private(set) var levels: [Float] = []

    let player = StemPlayer()
    /// The part of the song on screen.
    let timeline = Timeline()
    @ObservationIgnored private let recorder = SystemAudioRecorder()
    @ObservationIgnored private var recordingURL: URL?
    @ObservationIgnored private var meter: Timer?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private var rates: [String: Double] = UserDefaults.standard.dictionary(forKey: "rates") as? [String: Double] ?? [:]

    static let library = Engine.debugFolder("library") ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appending(path: "Stems")

    init() {
        Project.unpack(into: Self.library)
        refresh()
        player.mixChanged = { [weak self] in self?.saveMix() }
        // Space and Return work as in Logic wherever the focus is; as menu shortcuts alone, a focused list or button takes them.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handles(event) ?? false } ? nil : event
        }
        // Quitting stops the helper too; left alone it would go on splitting or downloading unseen.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let process = self?.process, process.isRunning { process.terminate() }
                self?.setup.stop()
            }
        }
        // Files can be moved, renamed or put in the Trash in Finder meanwhile.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        if engineReady { Task { await loadOptions() } }
    }

    private func handles(_ event: NSEvent) -> Bool {
        let keys = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard engineReady, phase == .done, keys.isEmpty || keys == .command,
              let window = event.window, window === NSApp.mainWindow, window.attachedSheet == nil, NSApp.modalWindow == nil,
              !(window.firstResponder is NSText) else { return false }
        if keys == .command {      // the menu's own copy of these can be asleep until the menu is first opened
            switch event.keyCode {
            case 123: timeline.zoom(by: 1 / 1.5, playhead: player.position)
            case 124: timeline.zoom(by: 1.5, playhead: player.position)
            default: return false
            }
            return true
        }
        switch event.keyCode {
        case 49: if !event.isARepeat { player.toggle() }      // Space
        case 36, 76: goToBeginning()                          // Return, Enter
        default:
            switch event.charactersIgnoringModifiers {
            case "c": if !event.isARepeat { toggleLoop() }
            case "z": if !event.isARepeat { zoomToFit() }
            case ",": skip(-10)
            case ".": skip(10)
            default: return false
            }
        }
        return true
    }

    func skip(_ seconds: Double) { player.seek(to: player.position + seconds); timeline.reveal(player.position) }
    func goToBeginning() { player.goToBeginning(); timeline.reveal(player.position) }
    func toggleLoop() { player.toggleLoop(in: timeline.start...timeline.end) }

    /// Shows the loop when it is on and isn't what is on screen already, and otherwise the whole song.
    func zoomToFit() {
        if let loop = player.loop, loop.isOn, !timeline.isZoomed { timeline.show(loop.start, loop.end) } else { timeline.showAll() }
    }

    private func saveMix() {
        guard var project = current else { return }
        project.mix = player.mix; project.loop = player.loop
        current = project
        do { try project.write() } catch {
            let name = project.folder.lastPathComponent
            problem = FileManager.default.fileExists(atPath: project.folder.path) ? "Changes to \(name) can't be saved. \(error.localizedDescription)"
                : "\(name) was moved, renamed or deleted, so changes aren't being saved. Open it again from where it is now."
        }
        replace(project)
    }

    private func replace(_ project: Project) {
        if let index = files.firstIndex(where: { $0.id == project.id }) { files[index] = project }
        if let index = splits.firstIndex(where: { $0.id == project.id }) { splits[index] = project }
    }

    private func refresh() {
        splits = Project.all(in: Self.library)
        files = Project.opened(in: Self.library)
    }

    // MARK: saving

    /// ⌘S. The first time it asks for a name and place; after that changes are already kept as they are made.
    func save() {
        guard phase == .done, !isSaving, let current else { return }
        guard current.isFile else { saveAs(); return }
        problem = nil; notice = nil
        saveMix()
        if problem == nil { notice = "Saved \(current.folder.lastPathComponent)." }
    }

    func saveAs() {
        guard phase == .done, !isSaving, let current else { return }
        problem = nil; notice = nil
        let panel = NSSavePanel()
        panel.title = "Save Project"
        panel.message = "The project holds the stems, the mix and the loop."
        panel.allowedContentTypes = [.stemsProject]
        panel.nameFieldStringValue = current.song
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await save(to: url) }
    }

    /// Copies the open project to a .stem file and goes on working in that file.
    func save(to url: URL) async {
        guard let original = current, !isSaving else { return }
        if url.standardizedFileURL.path == original.folder.standardizedFileURL.path { save(); return }
        isSaving = true; problem = nil; notice = "Saving \(url.lastPathComponent)"
        let result = await Task.detached { Result { try original.copied(to: url) } }.value
        isSaving = false; notice = nil
        switch result {
        case .success(let copy):
            let copy = Project(at: Project.remember(copy.folder, in: Self.library)) ?? copy
            refresh()
            // The mix can have changed during the copy, or another project been opened.
            if phase == .done, current?.id == original.id {
                current = copy; stems = copy.stems; title = copy.song
                saveMix()
            }
            if problem == nil { notice = "Saved \(url.lastPathComponent) in \(url.deletingLastPathComponent().lastPathComponent)." }
        case .failure(let error):
            problem = "The project couldn't be saved. \(error.localizedDescription)"
        }
    }

    /// Takes a .stem file off the sidebar. The file stays where it is.
    func forget(_ project: Project) {
        Project.forget(project.folder, in: Self.library)
        if current?.id == project.id { close() }
        refresh()
    }

    // MARK: engine

    func finishSetup() {
        setup.isShown = false
        Task { await loadOptions() }
    }

    private func loadOptions() async {
        options = await Engine.options()
        if !options.contains(where: { $0.id == choice }), let first = options.first { choice = first.id }
        // Splits from before 0.8 didn't say how they were made, but their folder has the option's name.
        for var project in projects where project.made == nil {
            guard let option = options.first(where: { $0.name == project.option }) else { continue }
            project.note(option.recipe(overlap: option.overlap))
            replace(project)
            if current?.id == project.id { current?.made = project.made }
        }
    }

    // MARK: time estimates

    /// How long an option takes for the open song at the chosen overlap: its length times this Mac's measured speed (the
    /// engine's own figure until the option has run here once), plus the time to load the model. Speeds are kept as at the
    /// option's own overlap. With half the step between windows there are twice as many of them.
    func estimate(_ option: SplitOption) -> Double {
        duration * (rates[option.id] ?? option.rate) * (1 - option.overlap) / (1 - overlap) + 8
    }

    func toggleMaximum() {
        if overlap == Overlap.maximum { overlap = beforeMaximum[choice] ?? option?.overlap ?? 0.25 }
        else { beforeMaximum[choice] = overlap; overlap = Overlap.maximum }
    }

    static func about(_ seconds: Double) -> String {
        if seconds < 50 { return "about \(max(5, Int((seconds / 5).rounded()) * 5)) seconds" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "about \(minutes) minute\(minutes == 1 ? "" : "s")" }
        let hours = minutes / 60, rest = (minutes % 60) / 5 * 5
        return "about \(hours) hour\(hours == 1 ? "" : "s")" + (rest > 0 ? " \(rest) minutes" : "")
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: opening audio and projects

    /// Opens a .stem file, or audio to split.
    func open(_ url: URL) {
        guard phase != .recording, phase != .splitting else {
            notice = "Open \(url.lastPathComponent) once this has finished."
            return
        }
        if url.pathExtension.lowercased() == Project.fileExtension {
            guard Project(at: url) != nil, let project = Project(at: Project.remember(url, in: Self.library)) else {
                problem = "\(url.lastPathComponent) has no stems in it."
                return
            }
            refresh()
            open(project)
            return
        }
        guard let file = try? AVAudioFile(forReading: url) else {
            problem = "\(url.lastPathComponent) isn't an audio file Stems can read."
            return
        }
        player.stop()
        problem = nil; notice = nil
        source = url
        title = url.deletingPathExtension().lastPathComponent
        duration = Double(file.length) / file.fileFormat.sampleRate
        stems = []; current = nil; selected = []
        phase = .ready
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .stemsProject]
        panel.title = "Open"; panel.message = "Choose a song to split, or a project."
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    /// Opens a split made earlier, ready to play.
    func open(_ project: Project) {
        guard phase != .recording, phase != .splitting else { return }
        problem = nil; notice = nil
        source = project.source.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        title = project.song
        stems = project.stems
        current = project
        showsQuiet = false; selected = []
        player.load(stems, mix: project.mix, loop: project.loop)
        duration = player.duration
        timeline.reset(duration: duration)
        phase = .done
    }

    func showInFinder(_ project: Project) {
        NSWorkspace.shared.activateFileViewerSelecting([project.folder])
    }

    func trash(_ project: Project) {
        do {
            try FileManager.default.trashItem(at: project.folder, resultingItemURL: nil)
            if project.isFile { Project.forget(project.folder, in: Self.library) }
            let song = project.folder.deletingLastPathComponent()      // drop the song's folder once it holds nothing
            if !project.isFile, (try? FileManager.default.contentsOfDirectory(at: song, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?.isEmpty == true {
                try? FileManager.default.trashItem(at: song, resultingItemURL: nil)
            }
        } catch {
            problem = error.localizedDescription
            return
        }
        if current?.id == project.id { close() }
        refresh()
    }

    func close() {
        player.stop()
        source = nil; stems = []; current = nil; selected = []; problem = nil; notice = nil
        phase = .empty
    }

    // MARK: recording

    func record() {
        guard phase != .recording, phase != .splitting else { return }
        close()
        let folder = Self.library.appending(path: "Recordings")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stamp = format.string(from: .now)
        let url = folder.appending(path: "Recording \(stamp).wav")
        do {
            try recorder.start(writingTo: url)
        } catch {
            problem = (error as? SystemAudioRecorder.Failure)?.message ?? error.localizedDescription
            return
        }
        problem = nil; notice = nil
        recordingURL = url
        recordedSeconds = 0; levels = []
        phase = .recording
        meter = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.levels = self.levels.suffix(199) + [min(1, self.recorder.takeLevel())]
                self.recordedSeconds = self.recorder.seconds
            }
        }
    }

    func stopRecording() {
        meter?.invalidate(); meter = nil
        recorder.stop()
        phase = .empty
        guard let url = recordingURL else { return }
        if recordedSeconds < 1 {
            try? FileManager.default.removeItem(at: url)
            problem = "Nothing was recorded. If macOS asked, allow Stems to record system audio in System Settings, Privacy & Security."
        } else {
            open(url)
        }
    }

    // MARK: splitting

    func split() async {
        guard engineReady, let source, let option else { return }
        let overlap = overlap, normalizes = normalizes
        problem = nil; notice = nil
        progress = 0; secondsLeft = estimate(option); status = "Loading the model"
        phase = .splitting
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Splitting stems")
        defer { if let awake { ProcessInfo.processInfo.endActivity(awake) }; awake = nil; process = nil }

        let out = Self.library.appending(path: source.deletingPathExtension().lastPathComponent).appending(path: option.title(overlap: overlap, normalized: normalizes))
        let input = await Self.readable(source)
        let process = Process()
        self.process = process
        var finished: [Stem]?
        var failure: String?
        let events = AsyncStream<EngineEvent> { stream in
            Task.detached {
                _ = await Engine.run(Engine.python, [Engine.script.path, "split", "--option", option.id, "--overlap", String(overlap), "--input", input.path,
                                                     "--out", out.path, "--models", Engine.models.path] + (normalizes ? ["--normalize"] : []), process: process) { line in
                    if let event = Engine.parse(line) { stream.yield(event) }
                }
                stream.finish()
            }
        }
        for await event in events {
            switch event {
            case .download(let done, let of):
                status = "Downloading the model"
                progress = of > 0 ? Double(done) / Double(of) : 0
                secondsLeft = nil
            case .loading:
                status = "Loading the model"; progress = 0
            case .start:
                status = "Splitting"; progress = 0
            case .window(let done, let of, let seconds):
                status = "Splitting"
                progress = Double(done) / Double(of)
                secondsLeft = seconds / Double(done) * Double(of - done)
            case .done(let stems, let splitSeconds, let audioSeconds):
                finished = stems
                if audioSeconds > 20 {     // short clips are mostly start-up time and would skew the figure
                    rates[option.id] = splitSeconds / audioSeconds * (1 - overlap) / (1 - option.overlap)
                    UserDefaults.standard.set(rates, forKey: "rates")
                }
            case .error(let message):
                failure = message
            }
        }
        if input != source { try? FileManager.default.removeItem(at: input) }
        guard phase == .splitting else { return }      // cancelled
        if let finished, !finished.isEmpty {
            stems = finished
            let project = Project(folder: out, source: source, stems: finished, made: option.recipe(overlap: overlap, normalized: normalizes))
            do { try project.write() } catch { problem = "The split couldn't be saved. \(error.localizedDescription)" }
            current = project
            showsQuiet = false; selected = []
            refresh()
            player.load(finished)
            timeline.reset(duration: player.duration)
            phase = .done
            NSApp.requestUserAttention(.informationalRequest)
        } else {
            problem = failure ?? "Splitting stopped. Details are in \(Engine.log.path)."
            phase = .ready
        }
    }

    func cancel() {
        phase = .ready
        process?.terminate()
    }

    func again() {
        player.stop()
        phase = .ready
    }

    // MARK: getting audio out

    /// What a bounce holds: the selected tracks, or with none selected, everything that can be heard.
    var bounced: [Stem] { stems.filter { selected.isEmpty ? player.isAudible($0.name) : selected.contains($0.name) } }

    /// Asks where to, then mixes the tracks at their fader levels into one WAV or MP3.
    func bounce() {
        let tracks = bounced
        guard phase == .done, !isBouncing else { return }
        problem = nil; notice = nil
        guard !tracks.isEmpty else { problem = "Every track is silent. Select the tracks to bounce, or unmute one."; return }
        let panel = NSSavePanel()
        panel.title = "Bounce"; panel.prompt = "Bounce"
        panel.message = tracks.count == stems.count ? "All tracks" : tracks.map(\.title).joined(separator: ", ")
        panel.allowedContentTypes = [.wav, .mp3]
        panel.showsContentTypes = true
        panel.currentContentType = UserDefaults.standard.string(forKey: "bounceType") == "mp3" ? .mp3 : .wav
        let parts = tracks.count == stems.count ? "" : tracks.count <= 3 ? " - " + tracks.map(\.title).joined(separator: ", ") : " - \(tracks.count) stems"
        panel.nameFieldStringValue = (title + parts).replacingOccurrences(of: "/", with: "-")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.pathExtension.lowercased(), forKey: "bounceType")
        Task { await bounce(tracks, to: url) }
    }

    func bounce(_ tracks: [Stem], to url: URL) async {
        isBouncing = true; notice = "Bouncing \(url.lastPathComponent)"
        let levels = tracks.flatMap { ["--track", $0.url.path, String(player.volume($0.name))] }
        let status = await Engine.run(Engine.python, [Engine.script.path, "bounce", "--out", url.path] + levels) { _ in }
        isBouncing = false; notice = nil
        if status == 0 { notice = "Bounced to \(url.lastPathComponent) in \(url.deletingLastPathComponent().lastPathComponent)." }
        else { problem = "The bounce didn't finish. Details are in \(Engine.log.path)." }
    }

    /// Asks for a folder, then copies the stems' own files into a new folder there: the selected tracks, or all of them.
    func exportStems() {
        guard phase == .done, !stems.isEmpty else { return }
        problem = nil; notice = nil
        let tracks = selected.isEmpty ? stems : bounced
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.title = "Export Stems"; panel.prompt = "Export"
        panel.message = "Choose where to put \(tracks.count == 1 ? "the stem" : "the \(tracks.count) stems"). They go in a new folder there."
        guard panel.runModal() == .OK, let place = panel.url else { return }
        Task { await export(tracks, to: place) }
    }

    func export(_ tracks: [Stem], to place: URL) async {
        let name = title.replacingOccurrences(of: "/", with: "-") + " stems"
        var folder = place.appending(path: name), number = 2
        while FileManager.default.fileExists(atPath: folder.path) { folder = place.appending(path: "\(name) \(number)"); number += 1 }
        let destination = folder
        notice = "Exporting \(tracks.count) stem\(tracks.count == 1 ? "" : "s")"
        let failure = await Task.detached { () -> String? in
            do {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                for stem in tracks { try FileManager.default.copyItem(at: stem.url, to: destination.appending(path: stem.title + ".wav")) }
                return nil
            } catch { return error.localizedDescription }
        }.value
        notice = nil
        if let failure { problem = "The stems couldn't be exported. \(failure)" }
        else { notice = "Exported to \(folder.lastPathComponent) in \(place.lastPathComponent)." }
    }

    /// Asks where to, writes a session for Logic with every stem on its own track, at its fader level, and opens it there.
    func exportToLogic() {
        guard phase == .done, !stems.isEmpty else { return }
        problem = nil; notice = nil
        let panel = NSSavePanel()
        panel.title = "Export to Logic"; panel.prompt = "Export"
        panel.message = "The session uses the stems where they are, in \(current?.isFile == true ? title + ".stem" : "Music, Stems")."
        panel.allowedContentTypes = [UTType(filenameExtension: "fcpxml") ?? .xml]
        panel.nameFieldStringValue = title.replacingOccurrences(of: "/", with: "-") + ".fcpxml"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do {
            try LogicSession.xml(name: title, tracks: stems.map { ($0.title, $0.url, player.volume($0.name)) })
                .write(to: file, atomically: true, encoding: .utf8)
        } catch {
            problem = "The session couldn't be written. \(error.localizedDescription)"
            return
        }
        if let logic = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.logic10") {
            NSWorkspace.shared.open([file], withApplicationAt: logic, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            notice = "Logic Pro isn't on this Mac. On a Mac that has it, open \(file.lastPathComponent) with File, Import, Final Cut Pro XML."
        }
    }

    func showInFinder() {
        if let current, current.isFile { showInFinder(current); return }
        guard let first = stems.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([first.url])
    }

    /// The engine reads WAV, AIFF, FLAC and MP3 itself. Anything else macOS can decode is copied to a WAV first.
    private nonisolated static func readable(_ url: URL) async -> URL {
        if ["wav", "aif", "aiff", "flac", "mp3"].contains(url.pathExtension.lowercased()) { return url }
        let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        guard let input = try? AVAudioFile(forReading: url),
              let output = try? AVAudioFile(forWriting: copy, settings: [
                  AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: input.processingFormat.sampleRate,
                  AVNumberOfChannelsKey: input.processingFormat.channelCount, AVLinearPCMBitDepthKey: 24,
                  AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]),
              let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 1 << 16) else { return url }
        while input.framePosition < input.length {
            guard (try? input.read(into: buffer)) != nil, buffer.frameLength > 0, (try? output.write(from: buffer)) != nil else { break }
        }
        return copy
    }
}
