import AVFoundation

/// What Stems does to files, with no window needed. The app and the `stems` command both go through here.
nonisolated enum Work {
    struct Failure: Error, LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static let library = Engine.debugFolder("library") ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appending(path: "Stems")

    // MARK: splitting

    /// How long an option takes for a song this long at an overlap: the length times this Mac's measured speed (the engine's own
    /// figure until the option has run here once), plus the time to load the model. Speeds are kept as at the option's own
    /// overlap. With half the step between windows there are twice as many of them.
    static func estimate(_ option: SplitOption, overlap: Double, duration: Double) -> Double {
        duration * (rates[option.id] ?? option.rate) * (1 - option.overlap) / (1 - overlap) + 8
    }

    private static var rates: [String: Double] { UserDefaults.standard.dictionary(forKey: "rates") as? [String: Double] ?? [:] }

    /// Splits a song into the library and saves the project. `update` hears how it goes. To stop it, terminate `process`.
    @MainActor static func split(_ source: URL, option: SplitOption, overlap: Double, normalized: Bool, process: Process,
                                 update: (EngineEvent) -> Void) async throws -> Project {
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Splitting stems")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let out = library.appending(path: source.deletingPathExtension().lastPathComponent).appending(path: option.title(overlap: overlap, normalized: normalized))
        let input = await readable(source)
        defer { if input != source { try? FileManager.default.removeItem(at: input) } }
        var finished: [Stem] = []
        var failure: String?
        let events = AsyncStream<EngineEvent> { stream in
            Task.detached {
                _ = await Engine.run(Engine.python, [Engine.script.path, "split", "--option", option.id, "--overlap", String(overlap), "--input", input.path,
                                                     "--out", out.path, "--models", Engine.models.path] + (normalized ? ["--normalize"] : []), process: process) { line in
                    if let event = Engine.parse(line) { stream.yield(event) }
                }
                stream.finish()
            }
        }
        for await event in events {
            update(event)
            if case .error(let message) = event { failure = message }
            guard case .done(let stems, let splitSeconds, let audioSeconds) = event else { continue }
            finished = stems
            if audioSeconds > 20 {     // short clips are mostly start-up time and would skew the figure
                var known = rates
                known[option.id] = splitSeconds / audioSeconds * (1 - overlap) / (1 - option.overlap)
                UserDefaults.standard.set(known, forKey: "rates")
            }
        }
        guard !finished.isEmpty else { throw Failure(failure ?? "Splitting stopped. Details are in \(Engine.log.path).") }
        try? FileManager.default.removeItem(at: out.appending(path: "cleaned"))      // made from the stems just replaced
        let project = Project(folder: out, source: source, stems: finished, made: option.recipe(overlap: overlap, normalized: normalized))
        try project.write()
        return project
    }

    /// The engine reads WAV, AIFF, FLAC and MP3 itself. Anything else macOS can decode is copied to a WAV first.
    private static func readable(_ url: URL) async -> URL {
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

    // MARK: cleaning up

    /// Makes cleaned copies of some of a project's stems, beside the originals. The caller notes the settings in the project.
    static func clean(_ stems: [Stem], _ cleanup: Cleanup, update: @escaping @Sendable (Double) -> Void) async throws {
        try await Cleaner.render(stems.map { ($0, cleanup) }, to: { $0.cleaned }, update: update)
    }

    /// Forgets the cleaned copy of a stem.
    static func original(_ stem: Stem) -> Stem {
        try? FileManager.default.removeItem(at: stem.cleaned)
        var stem = stem
        stem.cleanup = nil
        return stem
    }

    // MARK: recording

    /// A new file for a recording, named after the time.
    static func newRecording() -> URL {
        let folder = library.appending(path: "Recordings")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return folder.appending(path: "Recording \(format.string(from: .now)).wav")
    }

    // MARK: getting audio out

    /// Mixes the tracks at their fader levels into one WAV or MP3.
    static func bounce(_ tracks: [Stem], mix: Mix, to url: URL) async throws {
        let levels = tracks.flatMap { ["--track", $0.heard.path, String(mix.volume($0.name))] }
        guard await Engine.run(Engine.python, [Engine.script.path, "bounce", "--out", url.path] + levels, line: { _ in }) == 0 else {
            throw Failure("The bounce didn't finish. Details are in \(Engine.log.path).")
        }
    }

    /// Copies the stems' own files into a new folder in `place`, and returns that folder.
    static func export(_ tracks: [Stem], named title: String, to place: URL) async throws -> URL {
        let name = title.replacingOccurrences(of: "/", with: "-") + " stems"
        var folder = place.appending(path: name), number = 2
        while FileManager.default.fileExists(atPath: folder.path) { folder = place.appending(path: "\(name) \(number)"); number += 1 }
        let destination = folder
        try await Task.detached {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for stem in tracks { try FileManager.default.copyItem(at: stem.heard, to: destination.appending(path: stem.title + ".wav")) }
        }.value
        return destination
    }

    /// Writes a session for Logic with every stem on its own track, at its fader level.
    static func logic(_ stems: [Stem], mix: Mix, named title: String, to file: URL) throws {
        try LogicSession.xml(name: title, tracks: stems.map { ($0.title, $0.heard, mix.volume($0.name)) }).write(to: file, atomically: true, encoding: .utf8)
    }

    /// Writes a set for Ableton Live with every stem on its own track, at its fader level, muted if it can't be heard here.
    static func ableton(_ stems: [Stem], mix: Mix, music: Music?, to file: URL) throws {
        try AbletonSession.write(to: file, tracks: stems.map { ($0.title, $0.heard, mix.volume($0.name), mix.isAudible($0.name)) }, bpm: music?.bpm)
    }

    // MARK: tempo and key

    /// Measures a song's tempo and key from its stems as they were split. The beat tracker's checkpoint is downloaded the
    /// first time when it isn't inside the app.
    static func measure(_ project: Project, process: Process = Process()) async throws -> Music {
        guard Engine.isSetUp else { throw Failure("The engine isn't here yet. Run stems download first.") }
        let name = "muscriptor/beat_this-final0.ckpt", inside = Engine.models.appending(path: name)
        let beats = FileManager.default.fileExists(atPath: inside.path) ? inside : Engine.support.appending(path: "models/" + name)
        let found = Lines(), problems = Lines()
        let words = [Engine.script.path, "measure", "--beats", beats.path, "--stems"] + project.stems.map(\.url.path)
        let status = await Engine.run(Engine.python, words, process: process, logs: false) { line in
            switch Engine.parse(line) {
            case .measured: found.add(line)
            case .error(let message): problems.add(message)
            default: break
            }
        }
        guard status == 0, let line = found.all.last, case .measured(let music) = Engine.parse(line) else {
            throw Failure(problems.all.last ?? "The tempo and key couldn't be measured.")
        }
        return music
    }

    // MARK: MIDI

    /// MuScriptor's model. Its makers give it only to someone who has accepted its license, so it is inside the app only when
    /// whoever built the app had (see prepare.sh). Otherwise `fetchMIDI` puts it beside the other downloads.
    static var midiModels: URL {
        let inside = Engine.models.appending(path: "muscriptor"), own = Engine.support.appending(path: "models/muscriptor")
        return FileManager.default.fileExists(atPath: inside.appending(path: "model.safetensors").path) ? inside : own
    }
    static var hasMIDI: Bool { FileManager.default.fileExists(atPath: midiModels.appending(path: "model.safetensors").path) }
    static let noMIDI = "MuScriptor's model, which writes the MIDI, isn't on this Mac yet. Accept its license at "
        + "huggingface.co/MuScriptor/muscriptor-medium, then run these in Terminal: uvx hf auth login, and stems download midi."

    /// Downloads MuScriptor's model (1.2 GB) with the Hugging Face login on this Mac.
    static func fetchMIDI(process: Process = Process()) async throws {
        guard Engine.isSetUp else { throw Failure("The engine isn't here yet. Run stems download first.") }
        let folder = Engine.support.appending(path: "models/muscriptor"), problems = Lines()
        let status = await Engine.run(Engine.python, [Engine.script.path, "fetch-midi", "--models", folder.path], process: process) { line in
            if case .error(let message) = Engine.parse(line) { problems.add(message) }
        }
        guard status == 0 else { throw Failure(problems.all.last ?? "MuScriptor's model couldn't be downloaded. Details are in \(Engine.log.path).") }
    }

    /// Writes the notes played in a stem as a MIDI file, with the tempo and bar lines of the whole song. The notes are kept in
    /// the project's `midi` folder, so asking again takes no time unless the stem has been cleaned up differently since.
    /// To stop it, terminate `process`.
    static func midi(_ stem: Stem, in project: Project, to file: URL, process: Process = Process(), update: @escaping @Sendable (Double) -> Void) async throws {
        let files = FileManager.default
        let kept = project.folder.appending(path: "midi").appending(path: stem.name + ".mid")
        func changed(_ url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
        if let made = changed(kept), let heard = changed(stem.heard), made >= heard {} else {
            guard hasMIDI, Engine.isSetUp else { throw Failure(noMIDI) }
            let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Writing MIDI")
            defer { ProcessInfo.processInfo.endActivity(awake) }
            try files.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
            let problems = Lines()
            let words = [Engine.script.path, "midi", "--input", stem.heard.path, "--stem", stem.name, "--out", kept.path, "--models", midiModels.deletingLastPathComponent().path, "--tempo-from"]
            let status = await Engine.run(Engine.python, words + project.stems.map(\.url.path), process: process) { line in
                switch Engine.parse(line) {
                case .window(let done, let of, _): update(Double(done) / Double(max(of, 1)))
                case .error(let message): problems.add(message)
                default: break
                }
            }
            guard status == 0 else { throw Failure("\(stem.title) couldn't be written as MIDI. " + (problems.all.last ?? "Details are in \(Engine.log.path).")) }
        }
        if files.fileExists(atPath: file.path) { try files.removeItem(at: file) }
        try files.copyItem(at: kept, to: file)
    }

    // MARK: the library

    /// Puts a project in the Trash, and its song's folder once that holds nothing.
    static func trash(_ project: Project) throws {
        let files = FileManager.default
        try files.trashItem(at: project.folder, resultingItemURL: nil)
        if project.isFile { Project.forget(project.folder, in: library); return }
        let song = project.folder.deletingLastPathComponent()
        if (try? files.contentsOfDirectory(at: song, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?.isEmpty == true {
            try? files.trashItem(at: song, resultingItemURL: nil)
        }
    }

    /// Sent by the command when it has changed a project, so an open app can show it.
    static let changed = Notification.Name("org.froeh.stems.changed")
}
