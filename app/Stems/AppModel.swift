import AppKit
import AVFoundation
import Observation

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
    private(set) var stems: [Stem] = []
    /// The saved project on screen, once there is one. Its mix is written back as it changes.
    private(set) var current: Project?
    var showsQuiet = false
    /// Finished splits kept in the library, newest first.
    private(set) var projects = Project.all(in: AppModel.library)
    private(set) var problem: String?
    /// Something worth saying that isn't a failure.
    private(set) var notice: String?

    // Setting up the engine, once.
    private(set) var engineReady = Engine.isSetUp
    private(set) var setupStep: String?

    // While splitting.
    private(set) var progress: Double = 0
    private(set) var secondsLeft: Double?
    private(set) var status = ""

    // While recording.
    private(set) var recordedSeconds: Double = 0
    /// The loudness of the last few seconds, oldest first, ten a second.
    private(set) var levels: [Float] = []

    let player = StemPlayer()
    @ObservationIgnored private let recorder = SystemAudioRecorder()
    @ObservationIgnored private var recordingURL: URL?
    @ObservationIgnored private var meter: Timer?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private var rates: [String: Double] = UserDefaults.standard.dictionary(forKey: "rates") as? [String: Double] ?? [:]

    static let library = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appending(path: "Stems")

    init() {
        player.mixChanged = { [weak self] in self?.saveMix() }
        if engineReady { Task { await loadOptions() } }
    }

    private func saveMix() {
        guard var project = current else { return }
        project.mix = player.mix
        current = project
        project.write()
        if let index = projects.firstIndex(where: { $0.id == project.id }) { projects[index].mix = project.mix }
    }

    // MARK: engine

    var needsUV: Bool { !engineReady && Engine.uv == nil }

    func setUpEngine() async {
        problem = nil; notice = nil
        setupStep = "Getting ready"
        let ok = await Engine.setUp { step in Task { @MainActor in self.setupStep = step } }
        setupStep = nil
        engineReady = ok && Engine.isSetUp
        if engineReady { await loadOptions() } else { problem = "The setup didn't finish. Details are in \(Engine.log.path)." }
    }

    private func loadOptions() async {
        options = await Engine.options()
        if !options.contains(where: { $0.id == choice }), let first = options.first { choice = first.id }
    }

    // MARK: time estimates

    /// How long an option takes for the open song: its length times this Mac's measured speed (the engine's own
    /// figure until the option has run here once), plus the time to load the model.
    func estimate(_ option: SplitOption) -> Double { duration * (rates[option.id] ?? option.rate) + 8 }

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

    // MARK: opening audio

    func open(_ url: URL) {
        guard phase != .recording, phase != .splitting else { return }
        guard let file = try? AVAudioFile(forReading: url) else {
            problem = "\(url.lastPathComponent) isn't an audio file Stems can read."
            return
        }
        player.stop()
        problem = nil; notice = nil
        source = url
        title = url.deletingPathExtension().lastPathComponent
        duration = Double(file.length) / file.fileFormat.sampleRate
        stems = []; current = nil
        phase = .ready
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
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
        showsQuiet = false
        player.load(stems, mix: project.mix)
        duration = player.duration
        phase = .done
    }

    func showInFinder(_ project: Project) {
        NSWorkspace.shared.activateFileViewerSelecting([project.folder])
    }

    func trash(_ project: Project) {
        do {
            try FileManager.default.trashItem(at: project.folder, resultingItemURL: nil)
            let song = project.folder.deletingLastPathComponent()      // drop the song's folder once it holds nothing
            if (try? FileManager.default.contentsOfDirectory(at: song, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?.isEmpty == true {
                try? FileManager.default.trashItem(at: song, resultingItemURL: nil)
            }
        } catch {
            problem = error.localizedDescription
            return
        }
        if current?.id == project.id { close() }
        projects = Project.all(in: Self.library)
    }

    func close() {
        player.stop()
        source = nil; stems = []; current = nil; problem = nil; notice = nil
        phase = .empty
    }

    // MARK: recording

    func record() {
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
        guard let source, let option = options.first(where: { $0.id == choice }) else { return }
        problem = nil; notice = nil
        progress = 0; secondsLeft = estimate(option); status = "Loading the model"
        phase = .splitting
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Splitting stems")
        defer { if let awake { ProcessInfo.processInfo.endActivity(awake) }; awake = nil; process = nil }

        let out = Self.library.appending(path: source.deletingPathExtension().lastPathComponent).appending(path: option.name)
        let input = await Self.readable(source)
        let process = Process()
        self.process = process
        var finished: [Stem]?
        var failure: String?
        let events = AsyncStream<EngineEvent> { stream in
            Task.detached {
                _ = await Engine.run(Engine.python, [Engine.script.path, "split", "--option", option.id, "--input", input.path,
                                                     "--out", out.path, "--models", Engine.models.path], process: process) { line in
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
                    rates[option.id] = splitSeconds / audioSeconds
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
            let project = Project(folder: out, source: source, stems: finished)
            project.write()
            current = project
            showsQuiet = false
            projects = Project.all(in: Self.library)
            player.load(finished)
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

    /// Writes a session for Logic with every stem on its own track, at its fader level, and opens it there.
    func exportToLogic() {
        guard let folder = stems.first?.url.deletingLastPathComponent() else { return }
        problem = nil; notice = nil
        let file = folder.appending(path: title.replacingOccurrences(of: "/", with: "-") + ".fcpxml")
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
