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
    /// How tall each track is, in points. ⌘↑ and ⌘↓ go through the steps.
    static let heights: [Double] = [40, 54, 72, 96, 128, 170, 226]
    private(set) var trackHeight = heights.min { abs($0 - saved) < abs($1 - saved) } ?? 54 {
        didSet { UserDefaults.standard.set(trackHeight, forKey: "trackHeight") }
    }
    private static var saved: Double { UserDefaults.standard.object(forKey: "trackHeight") as? Double ?? 54 }

    // Cleaning up.
    enum Listening: String, CaseIterable { case cleaned = "Cleaned", original = "Original", removed = "Removed" }
    /// EasyAudio's presets and controls.
    private(set) var cleaner: Cleaner.Catalog?
    var showsCleanup = false
    /// The settings in the panel.
    var cleanup = Cleanup.automatic
    private(set) var listening = Listening.cleaned {
        didSet { if oldValue == .removed, listening != .removed { try? FileManager.default.removeItem(at: Self.removed) } }
    }
    /// Where what cleaning took out is kept while it is listened to.
    private static let removed = FileManager.default.temporaryDirectory.appending(path: "Stems removed \(ProcessInfo.processInfo.processIdentifier)")
    private(set) var isCleaning = false
    private(set) var cleaningProgress: Double = 0
    @ObservationIgnored private var cleaning: Task<Void, any Error>?
    /// Whether to clean the stems up as soon as they are split.
    var cleansUp = UserDefaults.standard.bool(forKey: "cleanUp") {
        didSet { UserDefaults.standard.set(cleansUp, forKey: "cleanUp") }
    }
    /// The stem whose notes are being written as MIDI, and how far along that is. One at a time: each needs the whole model.
    private(set) var writingMIDI: (stem: String, progress: Double)?
    @ObservationIgnored private var midiProcess: Process?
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

    static let library = Work.library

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
                self?.cleaning?.cancel()
                self?.cancelMIDI()
            }
        }
        // Files can be moved, renamed or put in the Trash in Finder meanwhile.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(); self?.followDisk() }
        }
        DistributedNotificationCenter.default().addObserver(forName: Work.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refresh()
                if self.phase == .done, let folder = self.current?.folder, !FileManager.default.fileExists(atPath: folder.path) { self.close() }
                self.followDisk()
            }
        }
        if engineReady { Task { await loadOptions() } }
        Task { cleaner = await Cleaner.catalog() }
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
            case 125: stepHeight(-1)
            case 126: stepHeight(1)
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

    var canGrow: Bool { trackHeight < Self.heights.last! }
    var canShrink: Bool { trackHeight > Self.heights[0] }
    func stepHeight(_ steps: Int) {
        let at = Self.heights.firstIndex(of: trackHeight) ?? 1
        trackHeight = Self.heights[min(max(at + steps, 0), Self.heights.count - 1)]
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

    /// Takes over a mix, loop or cleanup that the `stems` command changed in the open project.
    private func followDisk() {
        guard phase == .done, let open = current, let disk = Project(at: open.folder), disk.mix != open.mix || disk.loop != open.loop || disk.stems != open.stems else { return }
        if disk.stems != open.stems, !isCleaning {
            current?.stems = disk.stems; stems = disk.stems
            playHeard(Set(disk.stems.filter { !open.stems.contains($0) }.map(\.name)))
        }
        current?.mix = disk.mix; current?.loop = disk.loop
        player.setMix(disk.mix)
        player.setLoop(disk.loop)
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

    // MARK: cleaning up

    /// The stems the panel works on: the selected ones, or all.
    var cleanupTargets: [Stem] { selected.isEmpty ? stems : stems.filter { selected.contains($0.name) } }

    /// Shows how the selected stems were cleaned, when they were all cleaned alike.
    func showCleanupOfSelection() {
        let used = Set(cleanupTargets.map(\.cleanup))
        if !selected.isEmpty, used.count == 1, let one = used.first, let one { cleanup = one }
    }

    func cleanUp() {
        guard phase == .done, !isCleaning, let project = current else { return }
        let targets = cleanupTargets, settings = cleanup
        problem = nil; notice = nil
        Task {
            guard await clean(targets, settings) else { return }
            // Another project can have been opened, or this one saved as a file, meanwhile.
            if current?.id == project.id { note(settings, on: targets) }
            else if var project = Project(at: project.folder) {
                for index in project.stems.indices where targets.contains(where: { $0.name == project.stems[index].name }) { project.stems[index].cleanup = settings }
                try? project.write()
                refresh()
            }
        }
    }

    /// Makes the cleaned copies. False when that was cancelled or failed.
    private func clean(_ targets: [Stem], _ settings: Cleanup) async -> Bool {
        isCleaning = true; cleaningProgress = 0
        defer { isCleaning = false; cleaning = nil }
        let work = Task { try await Work.clean(targets, settings) { done in Task { @MainActor in self.advance(done) } } }
        cleaning = work
        do { try await work.value; return true } catch {
            if !work.isCancelled { problem = error.localizedDescription }
            return false
        }
    }

    private func advance(_ done: Double) {
        guard isCleaning else { return }
        cleaningProgress = max(cleaningProgress, done)
        if phase == .splitting { progress = cleaningProgress }
    }

    private func note(_ settings: Cleanup, on targets: [Stem]) {
        let names = Set(targets.map(\.name))
        for index in stems.indices where names.contains(stems[index].name) { stems[index].cleanup = settings }
        current?.stems = stems
        saveMix()
        playHeard(names)
    }

    func cancelCleaning() { cleaning?.cancel() }

    func removeCleanup() {
        guard phase == .done, !isCleaning else { return }
        let names = Set(cleanupTargets.filter { $0.cleanup != nil }.map(\.name))
        stems = stems.map { names.contains($0.name) ? Work.original($0) : $0 }
        current?.stems = stems
        saveMix()
        playHeard(names)
    }

    /// Back to playing the project as it is, with these tracks' files opened again.
    private func playHeard(_ names: Set<String>) {
        let changed = listening == .cleaned ? names : Set(stems.map(\.name))
        listening = .cleaned
        player.swap(Dictionary(uniqueKeysWithValues: stems.filter { changed.contains($0.name) }.map { ($0.name, $0.heard) }))
    }

    /// Plays the cleaned stems, their originals, or only what cleaning took out. The project itself doesn't change.
    func listen(to what: Listening) {
        guard phase == .done, !isCleaning, what != listening, let project = current else { return }
        let cleaned = stems.filter { $0.cleanup != nil }
        guard !cleaned.isEmpty else { return }
        func play(_ file: (Stem) -> URL, hushing: Set<String> = []) {
            listening = what
            player.swap(Dictionary(uniqueKeysWithValues: cleaned.map { ($0.name, file($0)) }), hushing: hushing)
        }
        switch what {
        case .cleaned: play(\.heard)
        case .original: play(\.url)
        case .removed:
            let folder = Self.removed
            problem = nil
            isCleaning = true; cleaningProgress = 0
            let work = Task {
                try await Cleaner.render(cleaned.map { ($0, $0.cleanup ?? .automatic) }, removed: true, to: { folder.appending(path: $0.name + ".wav") }) { done in
                    Task { @MainActor in self.advance(done) }
                }
            }
            cleaning = work
            Task {
                let result = await work.result
                isCleaning = false; cleaning = nil
                guard current?.id == project.id, phase == .done else { return }
                switch result {
                case .success: play({ folder.appending(path: $0.name + ".wav") }, hushing: Set(stems.filter { $0.cleanup == nil }.map(\.name)))
                case .failure(let error): if !work.isCancelled { problem = error.localizedDescription }
                }
            }
        }
    }

    // MARK: time estimates

    /// How long an option takes for the open song at the chosen overlap.
    func estimate(_ option: SplitOption) -> Double { Work.estimate(option, overlap: overlap, duration: duration) }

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
        if let split = splits.first(where: { $0.folder.standardizedFileURL.path == url.standardizedFileURL.path }) { open(split); return }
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
        showsQuiet = false; selected = []; listening = .cleaned
        player.load(stems, mix: project.mix, loop: project.loop)
        duration = player.duration
        timeline.reset(duration: duration)
        phase = .done
        measure()
    }

    private var measuring: Set<String> = []

    /// Finds the open project's tempo and key once, while it plays. They are kept in the project.
    private func measure() {
        guard var project = current, project.music == nil, Engine.isSetUp, !measuring.contains(project.id) else { return }
        measuring.insert(project.id)
        Task {
            defer { measuring.remove(project.id) }
            guard let music = try? await Work.measure(project) else { return }
            if let disk = Project(at: project.folder) { project = disk }      // the mix may have changed meanwhile
            project.note(music)
            if current?.id == project.id { current?.music = music }
            refresh()
        }
    }

    func showInFinder(_ project: Project) {
        NSWorkspace.shared.activateFileViewerSelecting([project.folder])
    }

    func trash(_ project: Project) {
        do { try Work.trash(project) } catch {
            problem = error.localizedDescription
            return
        }
        if current?.id == project.id { close() }
        refresh()
    }

    func close() {
        player.stop()
        listening = .cleaned
        source = nil; stems = []; current = nil; selected = []; problem = nil; notice = nil
        phase = .empty
    }

    // MARK: recording

    func record() {
        guard phase != .recording, phase != .splitting else { return }
        close()
        let url = Work.newRecording()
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
        let process = Process()
        self.process = process
        defer { self.process = nil }
        do {
            var project = try await Work.split(source, option: option, overlap: overlap, normalized: normalizes, process: process) { event in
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
                case .done, .midi, .measured, .error: break
                }
            }
            guard phase == .splitting else { return }      // cancelled
            if cleansUp {
                status = "Cleaning up"; progress = 0; secondsLeft = nil
                if await clean(project.stems, .automatic) {
                    for index in project.stems.indices { project.stems[index].cleanup = .automatic }
                    try project.write()
                }
                guard phase == .splitting else { refresh(); return }     // cancelled, but the split itself is finished and kept
            }
            listening = .cleaned
            stems = project.stems
            current = project
            showsQuiet = false; selected = []
            refresh()
            measure()
            player.load(stems)
            timeline.reset(duration: player.duration)
            phase = .done
            NSApp.requestUserAttention(.informationalRequest)
        } catch {
            guard phase == .splitting else { return }
            problem = error.localizedDescription
            phase = .ready
        }
    }

    func cancel() {
        phase = .ready
        process?.terminate()
        cleaning?.cancel()
    }

    func again() {
        player.stop()
        phase = .ready
    }

    // MARK: getting audio out

    /// What a bounce holds: the selected tracks, or with none selected, everything that can be heard.
    var bounced: [Stem] { stems.filter { selected.isEmpty ? player.mix.isAudible($0.name) : selected.contains($0.name) } }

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
        defer { isBouncing = false }
        do {
            try await Work.bounce(tracks, mix: player.mix, to: url)
            notice = "Bounced to \(url.lastPathComponent) in \(url.deletingLastPathComponent().lastPathComponent)."
        } catch { notice = nil; problem = error.localizedDescription }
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
        notice = "Exporting \(tracks.count) stem\(tracks.count == 1 ? "" : "s")"
        do {
            let folder = try await Work.export(tracks, named: title, to: place)
            notice = "Exported to \(folder.lastPathComponent) in \(place.lastPathComponent)."
        } catch { notice = nil; problem = "The stems couldn't be exported. \(error.localizedDescription)" }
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
            try Work.logic(stems, mix: player.mix, named: title, to: file)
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

    /// Asks where to, writes a Live set with every stem on its own track, at its fader level and the song's tempo, and opens it in Live.
    func exportToAbleton() {
        guard phase == .done, !stems.isEmpty else { return }
        problem = nil; notice = nil
        guard let live = AbletonSession.app else {
            problem = "Ableton Live isn't on this Mac. A Live set is made from the empty one inside Live."
            return
        }
        let panel = NSSavePanel()
        panel.title = "Export to Ableton Live"; panel.prompt = "Export"
        panel.message = "The set uses the stems where they are, in \(current?.isFile == true ? title + ".stem" : "Music, Stems")."
        panel.allowedContentTypes = [UTType(filenameExtension: "als") ?? .data]
        panel.nameFieldStringValue = title.replacingOccurrences(of: "/", with: "-") + ".als"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do {
            try Work.ableton(stems, mix: player.mix, music: current?.music, to: file)
        } catch {
            problem = "The set couldn't be written. \(error.localizedDescription)"
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: live, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Asks where to, then writes the notes played in one stem as a MIDI file.
    func exportMIDI(_ stem: Stem) {
        guard phase == .done, writingMIDI == nil, let project = current else { return }
        problem = nil; notice = nil
        guard Work.hasMIDI else { problem = Work.noMIDI; return }
        let panel = NSSavePanel()
        panel.title = "Export to MIDI"; panel.prompt = "Export"
        panel.message = "The notes played in \(stem.title), at the song's tempo."
        panel.allowedContentTypes = [.midi]
        panel.nameFieldStringValue = "\(title) - \(stem.title)".replacingOccurrences(of: "/", with: "-") + ".mid"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        Task { await exportMIDI(stem, in: project, to: file) }
    }

    func exportMIDI(_ stem: Stem, in project: Project, to file: URL) async {
        guard writingMIDI == nil else { return }
        let process = Process()
        midiProcess = process
        writingMIDI = (stem.name, 0); notice = "Writing \(stem.title) as MIDI"
        defer { writingMIDI = nil; midiProcess = nil }
        do {
            try await Work.midi(stem, in: project, to: file, process: process) { done in
                Task { @MainActor in if self.writingMIDI?.stem == stem.name { self.writingMIDI?.progress = done } }
            }
            notice = "Exported \(file.lastPathComponent) to \(file.deletingLastPathComponent().lastPathComponent)."
        } catch {
            notice = nil
            if midiProcess != nil { problem = error.localizedDescription }      // not when it was stopped
        }
    }

    func cancelMIDI() {
        guard let process = midiProcess else { return }
        midiProcess = nil
        if process.isRunning { process.terminate() }
    }

    func showInFinder() {
        if let current, current.isFile { showInFinder(current); return }
        guard let first = stems.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([first.url])
    }
}
