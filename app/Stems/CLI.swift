import AppKit
import AVFoundation

/// The `stems` command: what the window does, from a terminal or a script. Results go to standard output, progress and
/// problems to standard error. It ends with 0, or 1 for a failure, 2 for a command it doesn't understand, 130 when stopped.
enum CLI {
    nonisolated static let isRunning = CommandLine.arguments.dropFirst().first == "--cli"

    static func start() -> Never {
        Task {
            do {
                try await run(Array(CommandLine.arguments.dropFirst(2)))
                exit(0)
            } catch let error as Usage {
                complain(error.message + "\nSee stems help.")
                exit(2)
            } catch {
                complain(error.localizedDescription)
                exit(1)
            }
        }
        RunLoop.main.run()
        exit(0)
    }

    struct Usage: Error { let message: String }

    private static let help = """
    Splits songs into stems. The same projects as the Stems app.

    Making stems
      stems split FILE...            Split songs. Takes the settings below.
      stems record [FILE]            Record what the Mac is playing, until Control-C. --seconds N stops by itself,
                                     --split splits it afterwards, with the settings below.
          --stems 4|6|12|best        How many stems (6). best is 12 with the larger, slower model.
          --overlap 10-90|quick|max  How much the pieces overlap, in percent. More is smoother and slower.
          --normalize                Bring the song to just under full level first.
          --clean                    Clean the stems up afterwards.
          --estimate                 Only say how long it would take.

    Projects                         PROJECT is a song's name or part of it, song/split, or a .stem file.
      stems list                     Every project.
      stems show PROJECT             Its stems, mix and loop.
      stems measure PROJECT          Its tempo and key, measured from the stems and kept in the project.
      stems play PROJECT             Play it. --from TIME starts there, --stems A,B plays only those.
      stems mix PROJECT              Change the mix, which is saved:
          --mute A,B  --unmute A,B  --solo A,B  --unsolo A,B  (or all)
          --volume A=80,B=-3.5dB     In percent or decibels.
          --loop 0:08-0:14|on|off|none
          --reset                    Everything at full, nothing muted or soloed.
      stems clean PROJECT            Clean stems up with EasyAudio. The originals are kept.
          --stems A,B                Only those.
          --preset NAME              One of its presets, instead of choosing by stem.
          --set strength=0.5,mix=1   Move its controls off the preset.
          --off                      Back to the originals.
      stems cleaners                 The presets and controls.
      stems save PROJECT FILE.stem   Save it as a file.
      stems open PROJECT|FILE        Open it in the app.
      stems reveal PROJECT           Show it in Finder.
      stems trash PROJECT            Move it to the Trash.
      stems forget PROJECT           Take a .stem file off the list. The file stays.

    Getting audio out
      stems bounce PROJECT FILE      Mix what can be heard into a .wav or .mp3. --stems A,B mixes those instead.
      stems export PROJECT FOLDER    Copy the stems into a new folder there. --stems A,B copies only those.
      stems logic PROJECT FILE       Write a .fcpxml for Logic Pro. --open opens it there.
      stems ableton PROJECT FILE     Write an .als set for Ableton Live, which has to be on this Mac. --open opens it there.
      stems midi PROJECT STEM FILE   Write the notes played in one stem as a .mid file, at the song's tempo.

    Setting up
      stems models                   The engine and the models, and which are here.
      stems download [MODEL...]      Download the engine and those models, or everything.
      stems download midi            Download MuScriptor's model for MIDI, with this Mac's Hugging Face login.
      stems install [FOLDER]         Put the stems command on your path.

    --json gives list, show, split, record and models as JSON. --force replaces a file that is there.
    """

    private static func run(_ words: [String]) async throws {
        guard let command = words.first, !["help", "--help", "-h"].contains(command), !words.contains("--help") else { print(help); return }
        let rest = Array(words.dropFirst())
        let splitting: Set = ["stems", "overlap"], splitFlags: Set = ["normalize", "clean", "estimate", "json"]
        switch command {
        case "version", "--version": print(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
        case "split": try await split(Arguments(rest, values: splitting, flags: splitFlags))
        case "record": try await record(Arguments(rest, values: splitting.union(["seconds"]), flags: splitFlags.union(["split", "force"])))
        case "list": try list(Arguments(rest, flags: ["json"]))
        case "show":
            let words = try Arguments(rest, flags: ["json"])
            try show(find(words.only("a project")), json: words.has("json"))
        case "measure":
            var project = try find(Arguments(rest, flags: ["json"]).only("a project"))
            let music = try await Work.measure(project)
            project.note(music)
            tellApp()
            if rest.contains("--json") { try printJSON(music) } else { print(music.details) }
        case "play": try await play(Arguments(rest, values: ["from", "stems"]))
        case "mix": try mix(Arguments(rest, values: ["mute", "unmute", "solo", "unsolo", "volume", "loop"], flags: ["reset", "json"]))
        case "clean": try await clean(Arguments(rest, values: ["stems", "preset", "set"], flags: ["off", "json"]))
        case "cleaners": try await cleaners(Arguments(rest))
        case "save": try save(Arguments(rest, flags: ["force"]))
        case "open": try await open(Arguments(rest).only("a project or a file"))
        case "reveal": try NSWorkspace.shared.activateFileViewerSelecting([find(Arguments(rest).only("a project")).folder])
        case "trash":
            let project = try find(Arguments(rest).only("a project"))
            try Work.trash(project)
            tellApp()
            print("Moved \(name(project)) to the Trash.")
        case "forget":
            let project = try find(Arguments(rest).only("a project"))
            guard project.isFile else { throw Work.Failure("\(name(project)) is a split, not a .stem file. stems trash removes it.") }
            Project.forget(project.folder, in: Work.library)
            tellApp()
        case "bounce": try await bounce(Arguments(rest, values: ["stems"], flags: ["force"]))
        case "export": try await export(Arguments(rest, values: ["stems"]))
        case "logic": try await logic(Arguments(rest, flags: ["force", "open"]))
        case "ableton": try await ableton(Arguments(rest, flags: ["force", "open"]))
        case "midi": try await midi(Arguments(rest, flags: ["force"]))
        case "models": try models(Arguments(rest, flags: ["json"]))
        case "download": try await download(Arguments(rest).words)
        case "install": try install(Arguments(rest).words.first)
        default: throw Usage(message: "There is no command called \(command).")
        }
    }

    // MARK: making stems

    /// The settings of a split, read from the command.
    private static func settings(_ words: Arguments) async throws -> (option: SplitOption, overlap: Double) {
        guard Engine.isSetUp else { throw Work.Failure("The engine isn't here yet. Run stems download first.") }
        let options = await Engine.options()
        let ids = ["4": "demucs4", "6": "demucs6", "12": "deformer_s_quick", "best": "deformer_m"]
        let wanted = words["stems"] ?? "6"
        guard let id = ids[wanted.lowercased()] else { throw Usage(message: "--stems takes 4, 6, 12 or best, not \(wanted).") }
        guard let option = options.first(where: { $0.id == id }) else { throw Work.Failure("The engine didn't answer. Details are in \(Engine.log.path).") }
        guard let text = words["overlap"] else { return (option, option.overlap) }
        switch text.lowercased() {
        case "quick": return (option, Overlap.least)
        case "max": return (option, Overlap.maximum)
        default:
            guard let percent = Int(text.replacingOccurrences(of: "%", with: "")), 10...90 ~= percent else {
                throw Usage(message: "--overlap takes a percentage from 10 to 90, quick or max, not \(text).")
            }
            return (option, Double(percent) / 100)
        }
    }

    private static func split(_ words: Arguments) async throws {
        guard !words.words.isEmpty else { throw Usage(message: "Name a song to split.") }
        let songs = words.words.map(url)
        for song in songs { _ = try length(song) }      // before hours of work on the first, not after
        let chosen = try await settings(words)
        var made: [Project] = []
        for song in songs {
            if let project = try await split(song, chosen, words) { made.append(project) }
        }
        if words.has("json"), !words.has("estimate") { try printJSON(made.map(Record.init)) }
    }

    private static func split(_ song: URL, _ chosen: (option: SplitOption, overlap: Double), _ words: Arguments) async throws -> Project? {
        let (option, overlap) = chosen, normalized = words.has("normalize")
        let time = AppModel.about(Work.estimate(option, overlap: overlap, duration: try length(song)))
        if words.has("estimate") { print("\(song.lastPathComponent): \(option.title(overlap: overlap, normalized: normalized)), \(time)"); return nil }
        complain("\(song.lastPathComponent): \(option.title(overlap: overlap, normalized: normalized)), \(time)")
        let process = Process(), stop = onStop { process.terminate() }
        defer { stop.forEach { $0.cancel() }; clearLine() }
        var project = try await Work.split(song, option: option, overlap: overlap, normalized: normalized, process: process) { event in
            switch event {
            case .download(let done, let of): bar("Downloading the model", Double(done) / Double(max(of, 1)))
            case .loading: bar("Loading the model", 0)
            case .window(let done, let of, let seconds):
                bar("Splitting", Double(done) / Double(of), AppModel.about(seconds / Double(done) * Double(of - done)) + " left")
            default: break
            }
        }
        if words.has("clean") { project = try await clean(project, project.stems, .automatic) }
        clearLine()
        tellApp()
        if !words.has("json") { print(project.folder.path) }
        return project
    }

    private static func record(_ words: Arguments) async throws {
        // macOS asks for the right to record on behalf of the program in charge, which here is the terminal, and a terminal
        // can't ask. So the recording is done by a second copy of this program that answers for itself.
        if getenv("STEMS_IN_CHARGE") == nil { try await runInCharge(); return }
        let place = words.words.first.map(url) ?? Work.newRecording()
        guard words.words.count < 2 else { throw Usage(message: "Name one file to record to.") }
        guard place.pathExtension.lowercased() == "wav" else { throw Usage(message: "A recording is a .wav file.") }
        try makeWay(place, words)
        let limit = try words["seconds"].map { text in
            guard let seconds = Double(text), seconds > 0 else { throw Usage(message: "--seconds takes a number, not \(text).") }
            return seconds
        }
        let chosen = words.has("split") ? try await settings(words) : nil
        let recorder = SystemAudioRecorder()
        do { try recorder.start(writingTo: place) } catch { throw Work.Failure((error as? SystemAudioRecorder.Failure)?.message ?? error.localizedDescription) }
        var stopped = false, loudest: Float = 0
        let stop = onStop(exits: false) { stopped = true }
        if limit == nil { complain("Recording. Control-C stops.") }
        while !stopped, recorder.seconds < limit ?? .infinity {
            try? await Task.sleep(for: .milliseconds(100))
            let level = recorder.takeLevel()
            loudest = max(loudest, level)
            status("Recording \(AppModel.clock(recorder.seconds)) " + String(repeating: "▮", count: Int(level.squareRoot() * 20)))
        }
        let seconds = recorder.seconds
        recorder.stop()
        stop.forEach { $0.cancel() }
        clearLine()
        guard seconds > 0.5 else {
            try? FileManager.default.removeItem(at: place)
            throw Work.Failure("Nothing was recorded.")
        }
        if loudest == 0 { complain("The recording is silent. If something was playing, allow Stems in System Settings, Privacy & Security, Screen & System Audio Recording.") }
        guard let chosen else {
            if words.has("json") { try printJSON(["file": place.path]) } else { print(place.path) }
            return
        }
        if let project = try await split(place, chosen, words), words.has("json") { try printJSON([Record(project)]) }
    }

    /// Runs this same command again as a program of its own in macOS's eyes, and ends as it ends.
    private static func runInCharge() async throws {
        typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") {
            _ = unsafeBitCast(symbol, to: Disclaim.self)(&attributes, 1)
        }
        setenv("STEMS_IN_CHARGE", "1", 1)
        var pid: pid_t = 0
        var arguments = CommandLine.arguments.map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        guard let program = Bundle.main.executablePath, posix_spawn(&pid, program, nil, &attributes, &arguments, environ) == 0 else {
            throw Work.Failure("The recording wouldn't start.")
        }
        // Control-C reaches both; this one waits for the other to finish the file. A plain kill is passed on.
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let child = pid
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { kill(child, SIGTERM) }
        term.resume()
        let status = await Task.detached { var status: Int32 = 0; while waitpid(child, &status, 0) < 0, errno == EINTR {}; return status }.value
        exit(status & 0x7f == 0 ? (status >> 8) & 0xff : 1)
    }

    // MARK: projects

    private static func list(_ words: Arguments) throws {
        try words.none()
        let projects = all()
        if words.has("json") { try printJSON(projects.map(Record.init)); return }
        if projects.isEmpty { complain("No projects yet. stems split makes one.") }
        for project in projects { print(name(project) + (project.isFile ? "  (\(project.folder.path))" : "") + (project.made.map { "  [\($0.summary)]" } ?? "")) }
    }

    private static func show(_ project: Project, json: Bool) throws {
        if json { try printJSON(Record(project)); return }
        print(name(project))
        print(project.folder.path)
        if let made = project.made { print("Made with \(made.summary)") }
        if let music = project.music, !music.summary.isEmpty { print(music.summary) }
        if let loop = project.loop { print("Loop \(clock(loop.start))-\(clock(loop.end)), \(loop.isOn ? "on" : "off")") }
        print("")
        for stem in project.stems {
            let volume = "\(Int((project.mix.volume(stem.name) * 100).rounded()))%"
            let marks = (project.mix.muted.contains(stem.name) ? " muted" : "") + (project.mix.soloed.contains(stem.name) ? " solo" : "")
                + (project.mix.isAudible(stem.name) ? "" : " (not heard)") + (stem.isQuiet ? " (quiet stem)" : "") + (stem.cleanup.map { " (cleaned: \($0.summary))" } ?? "")
            print(stem.title.padding(toLength: 20, withPad: " ", startingAt: 0) + stem.name.padding(toLength: 14, withPad: " ", startingAt: 0)
                + String(repeating: " ", count: 4 - volume.count) + volume + Decibels.text(project.mix.volume(stem.name)).leftPadded(to: 10) + marks)
        }
    }

    private static func mix(_ words: Arguments) throws {
        var project = try find(words.only("a project"))
        let before = project
        if words.has("reset") { project.mix = Mix() }
        project.mix.muted.formUnion(try stems(words["mute"], in: project))
        project.mix.muted.subtract(try stems(words["unmute"], in: project))
        project.mix.soloed.formUnion(try stems(words["solo"], in: project))
        project.mix.soloed.subtract(try stems(words["unsolo"], in: project))
        for part in (words["volume"] ?? "").split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            let level = pair.count == 2 ? pair[1] : ""
            let volume = level.lowercased().hasSuffix("db") || level.lowercased() == "-inf" ? Decibels.volume(level) : Float(level.replacingOccurrences(of: "%", with: "")).map { $0 / 100 }
            guard let volume, 0...1 ~= volume else { throw Usage(message: "--volume takes a stem and a level, as in drums=80 or drums=-3.5dB, not \(part).") }
            for stem in try stems(pair[0], in: project) { project.mix.volumes[stem] = volume == 1 ? nil : volume }
        }
        switch words["loop"] {
        case nil: break
        case "none": project.loop = nil
        case "on"?, "off"?:
            guard project.loop != nil else { throw Work.Failure("There is no loop yet. Set one with --loop 0:08-0:14.") }
            project.loop?.isOn = words["loop"] == "on"
        case let text?:
            let ends = text.split(separator: "-").map(String.init).compactMap(seconds), song = try duration(project)
            guard ends.count == 2, ends[0] >= 0, ends[1] - ends[0] >= Loop.shortest, ends[1] <= song + 0.01 else {
                throw Usage(message: "--loop takes a start and an end within the song's \(clock(song)), as in 0:08-0:14, or on, off or none.")
            }
            project.loop = Loop(start: ends[0], end: min(ends[1], song))
        }
        if project != before {
            try project.write()
            tellApp()
        }
        try show(project, json: words.has("json"))
    }

    // MARK: cleaning up

    private static func clean(_ words: Arguments) async throws {
        var project = try find(words.only("a project"))
        let names = try stems(words["stems"], in: project), targets = project.stems.filter { names.isEmpty || names.contains($0.name) }
        if words.has("off") {
            project.stems = project.stems.map { stem in targets.contains(stem) ? Work.original(stem) : stem }
            try project.write()
        } else {
            guard let catalog = await Cleaner.catalog() else { throw Work.Failure("The cleaner is missing from the app.") }
            var cleanup = Cleanup.automatic
            if let wanted = words["preset"], wanted.lowercased() != "automatic" {
                guard let preset = catalog.presets.first(where: { $0.name.lowercased() == wanted.lowercased() }) else { throw Usage(message: "There is no preset called \(wanted). stems cleaners lists them.") }
                cleanup = Cleanup(preset: preset.name)
            }
            for part in (words["set"] ?? "").split(separator: ",") {
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                guard !cleanup.isAutomatic else { throw Usage(message: "--set goes with a --preset.") }
                guard pair.count == 2, let value = Float(pair[1]), let control = catalog.controls.first(where: { $0.id == pair[0] }), control.least...control.most ~= value else {
                    throw Usage(message: "--set takes a control and a value in its range, not \(part). stems cleaners lists them.")
                }
                cleanup.changes[control.id] = value
            }
            project = try await clean(project, targets, cleanup)
        }
        tellApp()
        try show(project, json: words.has("json"))
    }

    private static func clean(_ project: Project, _ targets: [Stem], _ cleanup: Cleanup) async throws -> Project {
        let work = Task { try await Work.clean(targets, cleanup) { done in Task { @MainActor in bar("Cleaning up", done) } } }
        let stop = onStop(exits: false) { work.cancel() }
        defer { stop.forEach { $0.cancel() }; clearLine() }
        do { try await work.value } catch is CancellationError { clearLine(); complain("Stopped."); exit(130) }
        var project = project
        for index in project.stems.indices where targets.contains(where: { $0.name == project.stems[index].name }) { project.stems[index].cleanup = cleanup }
        try project.write()
        return project
    }

    private static func cleaners(_ words: Arguments) async throws {
        try words.none()
        guard let catalog = await Cleaner.catalog() else { throw Work.Failure("The cleaner is missing from the app.") }
        print("Presets\n  Automatic\n" + catalog.presets.map { "  " + $0.name }.joined(separator: "\n"))
        for group in catalog.groups {
            print("\n" + group)
            for control in catalog.controls where control.group == group {
                let range = control.isSwitch ? "0 or 1" : control.choices.isEmpty ? "\(control.least.formatted())...\(control.most.formatted())"
                    : control.choices.enumerated().map { "\($0.offset) \($0.element)" }.joined(separator: ", ")
                print("  " + control.id.padding(toLength: 18, withPad: " ", startingAt: 0) + control.name + ": " + range)
            }
        }
    }

    private static func save(_ words: Arguments) throws {
        let (project, file) = try projectAndPlace(words, "a .stem file")
        guard file.pathExtension.lowercased() == Project.fileExtension else { throw Usage(message: "A project is saved as a .stem file.") }
        guard file.standardizedFileURL.path != project.folder.standardizedFileURL.path else { throw Work.Failure("That is the project itself. Its changes are already saved.") }
        try makeWay(file, words)
        let saved = Project.remember(try project.copied(to: file).folder, in: Work.library)
        tellApp()
        print(saved.path)
    }

    private static func open(_ text: String) async throws {
        let file = url(text)
        let isAudio = (try? AVAudioFile(forReading: file)) != nil
        try await openInApp(isAudio ? file : find(text).folder)
    }

    private static func openInApp(_ file: URL) async throws {
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: playing

    private static func play(_ words: Arguments) async throws {
        let project = try find(words.only("a project"))
        var heard = project.mix
        if words["stems"] != nil { heard = Mix(volumes: heard.volumes, soloed: try stems(words["stems"], in: project)) }
        let player = StemPlayer()
        player.load(project.stems, mix: heard, loop: project.loop, draws: false)
        guard player.duration > 0 else { throw Work.Failure("The stems couldn't be opened.") }
        if let text = words["from"] {
            guard let start = seconds(text), 0..<player.duration ~= start else { throw Usage(message: "--from takes a time within the song's \(clock(player.duration)), not \(text).") }
            player.position = start
            player.play()
        } else { player.toggle() }

        // Single keys, without Return, for as long as this plays.
        var ended = false
        var terminal = termios()
        let hasKeys = isatty(STDIN_FILENO) == 1 && tcgetattr(STDIN_FILENO, &terminal) == 0
        let before = terminal
        func restore() { if hasKeys { var old = before; tcsetattr(STDIN_FILENO, TCSANOW, &old) } }
        if hasKeys {
            terminal.c_lflag &= ~UInt(ICANON | ECHO)
            tcsetattr(STDIN_FILENO, TCSANOW, &terminal)
            complain("Space plays and pauses, Return goes to the beginning, C is the loop, comma and period skip 10 seconds, Q ends.")
        }
        let stop = onStop(exits: false) { ended = true }
        let keys = hasKeys ? DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main) : nil
        keys?.setEventHandler {
            var key: UInt8 = 0
            guard read(STDIN_FILENO, &key, 1) == 1 else { ended = true; return }
            switch Character(UnicodeScalar(key)) {
            case " ": player.toggle()
            case "\n", "\r": player.goToBeginning()
            case "c", "C": player.toggleLoop(in: 0...player.duration)
            case ",": player.seek(to: player.position - 10)
            case ".": player.seek(to: player.position + 10)
            case "q", "Q": ended = true
            default: break
            }
        }
        keys?.resume()
        defer { keys?.cancel(); restore(); stop.forEach { $0.cancel() }; clearLine() }
        while !ended {
            let loop = player.loop.map { $0.isOn ? "  loop \(clock($0.start))-\(clock($0.end))" : "" } ?? ""
            status("\(player.isPlaying ? "▶" : "❚❚") \(AppModel.clock(player.position)) / \(AppModel.clock(player.duration))\(loop)")
            if !player.isPlaying, !hasKeys || player.position >= player.duration - 0.01 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        player.stop()
    }

    // MARK: getting audio out

    private static func bounce(_ words: Arguments) async throws {
        let (project, file) = try projectAndPlace(words, "a .wav or .mp3 file")
        guard ["wav", "mp3"].contains(file.pathExtension.lowercased()) else { throw Usage(message: "A bounce is a .wav or .mp3 file.") }
        guard Engine.isSetUp else { throw Work.Failure("The engine isn't here yet. Run stems download first.") }
        let chosen = try stems(words["stems"], in: project)
        let tracks = project.stems.filter { chosen.isEmpty ? project.mix.isAudible($0.name) : chosen.contains($0.name) }
        guard !tracks.isEmpty else { throw Work.Failure("Every stem is silent. Unmute one, or name some with --stems.") }
        try makeWay(file, words)
        try await Work.bounce(tracks, mix: project.mix, to: file)
        print(file.path)
    }

    private static func export(_ words: Arguments) async throws {
        let (project, place) = try projectAndPlace(words, "a folder")
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: place.path, isDirectory: &isFolder), isFolder.boolValue else { throw Work.Failure("There is no folder at \(place.path).") }
        let chosen = try stems(words["stems"], in: project)
        print(try await Work.export(project.stems.filter { chosen.isEmpty || chosen.contains($0.name) }, named: project.song, to: place).path)
    }

    private static func logic(_ words: Arguments) async throws {
        let (project, file) = try projectAndPlace(words, "a .fcpxml file")
        guard file.pathExtension.lowercased() == "fcpxml" else { throw Usage(message: "A session for Logic is a .fcpxml file.") }
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.logic10")
        try makeWay(file, words)
        try Work.logic(project.stems, mix: project.mix, named: project.song, to: file)
        print(file.path)
        guard words.has("open") else { return }
        guard let app else { throw Work.Failure("Logic Pro isn't on this Mac.") }
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    private static func ableton(_ words: Arguments) async throws {
        let (project, file) = try projectAndPlace(words, "an .als file")
        guard file.pathExtension.lowercased() == "als" else { throw Usage(message: "A set for Ableton Live is an .als file.") }
        try makeWay(file, words)
        try Work.ableton(project.stems, mix: project.mix, music: project.music, to: file)
        print(file.path)
        guard words.has("open"), let app = AbletonSession.app else { return }
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    private static func midi(_ words: Arguments) async throws {
        guard words.words.count == 3 else { throw Usage(message: "Name a project, one of its stems and a .mid file.") }
        let project = try find(words.words[0]), file = url(words.words[2])
        guard ["mid", "midi"].contains(file.pathExtension.lowercased()) else { throw Usage(message: "MIDI is a .mid file.") }
        let names = try stems(words.words[1], in: project)
        guard names.count == 1, let stem = project.stems.first(where: { names.contains($0.name) }) else { throw Usage(message: "Name one stem. Each gets a file of its own.") }
        guard Work.hasMIDI else { throw Work.Failure(Work.noMIDI) }
        try makeWay(file, words)
        let process = Process(), stop = onStop { process.terminate() }
        defer { stop.forEach { $0.cancel() }; clearLine() }
        bar("Writing MIDI", 0)
        try await Work.midi(stem, in: project, to: file, process: process) { done in Task { @MainActor in bar("Writing MIDI", done) } }
        clearLine()
        print(file.path)
    }

    // MARK: setting up

    private static func models(_ words: Arguments) throws {
        try words.none()
        let items = [Download.engine] + Download.models
        if words.has("json") {
            struct Item: Encodable { let id, name: String; let bytes: Int64; let installed: Bool }
            try printJSON(items.map { Item(id: $0.id, name: $0.name, bytes: $0.bytes, installed: $0.isInstalled) })
            return
        }
        for item in items {
            print(item.id.padding(toLength: 14, withPad: " ", startingAt: 0) + item.name.padding(toLength: 18, withPad: " ", startingAt: 0)
                + (item.isInstalled ? "here" : "not here, \(item.id == Download.engine.id ? "about " : "")\(item.bytes.formatted(.byteCount(style: .file)))"))
        }
    }

    private static func download(_ names: [String]) async throws {
        if names == ["midi"] {
            guard !Work.hasMIDI else { print("MuScriptor's model is here."); return }
            print("Downloading MuScriptor's model, 1.2 GB.")
            let process = Process(), stop = onStop { process.terminate() }
            defer { stop.forEach { $0.cancel() } }
            try await Work.fetchMIDI(process: process)
            print("MuScriptor's model is here.")
            return
        }
        let known = Set(([.engine] + Download.models).map(\.id))
        if let odd = names.first(where: { !known.contains($0) }) { throw Usage(message: "There is no model called \(odd). stems models lists them.") }
        let setup = Setup()
        if !names.isEmpty { setup.picked = Set(names) }
        guard !setup.wanted.isEmpty else { print("Everything is here."); return }
        guard !setup.needsUV else { throw Work.Failure("Stems builds its engine with uv, which isn't on this Mac. Install it with brew install uv.") }
        let stop = onStop { setup.stop() }
        let watch = Task {
            while !Task.isCancelled {
                let name = ([Download.engine] + Download.models).first { $0.id == setup.running?.id }?.name ?? "Downloading"
                bar(name, Double(setup.done) / Double(max(setup.total, 1)), "\(setup.done.formatted(.byteCount(style: .file))) of about \(setup.total.formatted(.byteCount(style: .file)))")
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        await setup.start()
        watch.cancel(); stop.forEach { $0.cancel() }; clearLine()
        if let problem = setup.problem { throw Work.Failure(problem) }
        print("Everything is here.")
    }

    /// Links the command into a folder on the path.
    private static func install(_ folder: String?) throws {
        let files = FileManager.default, home = NSHomeDirectory()
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let usual = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        let place = folder.map { url($0).path } ?? usual.first { path.contains($0) && files.isWritableFile(atPath: $0) } ?? usual[0]
        guard let script = Bundle.main.resourceURL?.appending(path: "stems").path else { throw Work.Failure("The command is missing from the app.") }
        try files.createDirectory(atPath: place, withIntermediateDirectories: true)
        let link = place + "/stems"
        if let old = try? files.destinationOfSymbolicLink(atPath: link), old.hasSuffix("Stems.app/Contents/Resources/stems") { try files.removeItem(atPath: link) }
        guard !files.fileExists(atPath: link) else { throw Work.Failure("There is already something else at \(link).") }
        try files.createSymbolicLink(atPath: link, withDestinationPath: script)
        print(link)
        if !path.contains(place) { complain("\(place) isn't on your path. Add it with:\n  echo 'export PATH=\"\(place):$PATH\"' >> ~/.zshrc") }
    }

    // MARK: finding things

    private static func all() -> [Project] {
        Project.unpack(into: Work.library)
        return Project.opened(in: Work.library) + Project.all(in: Work.library)
    }

    private static func name(_ project: Project) -> String { project.isFile ? project.folder.lastPathComponent : "\(project.song)/\(project.option)" }

    /// The project someone means: a path, its full name, its song, or a part of its name that no other has.
    private static func find(_ text: String) throws -> Project {
        let place = url(text)
        if text.contains("/") || place.pathExtension.lowercased() == Project.fileExtension, FileManager.default.fileExists(atPath: place.path), let project = Project(at: place) { return project }
        let projects = all()
        func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        for matches in [projects.filter { same(name($0), text) }, projects.filter { same($0.song, text) }, projects.filter { name($0).localizedStandardContains(text) }] {
            if matches.count == 1 { return matches[0] }
            if matches.count > 1 { throw Work.Failure("More than one project is called that:\n" + matches.map { "  " + (($0.isFile ? $0.folder.path : name($0))) }.joined(separator: "\n")) }
        }
        throw Work.Failure("There is no project called \(text). stems list shows them all.")
    }

    /// Stems named in a list, by either of their names. "all" is every one.
    private static func stems(_ list: String?, in project: Project) throws -> Set<String> {
        guard let list else { return [] }
        if list.lowercased() == "all" { return Set(project.stems.map(\.name)) }
        let names = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard !names.isEmpty else { throw Usage(message: "Name some stems: " + project.stems.map(\.name).joined(separator: ", ")) }
        return Set(try names.map { wanted in
            guard let stem = project.stems.first(where: { $0.name.lowercased() == wanted || $0.title.lowercased() == wanted }) else {
                throw Work.Failure("There is no stem called \(wanted). This project has " + project.stems.map(\.name).joined(separator: ", ") + ".")
            }
            return stem.name
        })
    }

    private static func projectAndPlace(_ words: Arguments, _ what: String) throws -> (Project, URL) {
        guard words.words.count == 2 else { throw Usage(message: "Name a project and \(what).") }
        return (try find(words.words[0]), url(words.words[1]))
    }

    /// Refuses to replace a file unless told to.
    private static func makeWay(_ file: URL, _ words: Arguments) throws {
        guard FileManager.default.fileExists(atPath: file.path) else {
            guard FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path) else { throw Work.Failure("There is no folder at \(file.deletingLastPathComponent().path).") }
            return
        }
        guard words.has("force") else { throw Work.Failure("\(file.path) is already there. --force replaces it.") }
    }

    private static func url(_ text: String) -> URL { URL(filePath: (text as NSString).expandingTildeInPath).standardizedFileURL }

    private static func length(_ file: URL) throws -> Double {
        guard let audio = try? AVAudioFile(forReading: file) else { throw Work.Failure("\(file.path) isn't an audio file Stems can read.") }
        return Double(audio.length) / audio.fileFormat.sampleRate
    }

    private static func duration(_ project: Project) throws -> Double { try project.stems.map { try length($0.url) }.max() ?? 0 }

    /// "83.5" or "1:23.5".
    private static func seconds(_ text: String) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
        guard !parts.isEmpty, parts.count <= 3, !parts.contains(where: { $0 == nil || !$0!.isFinite }) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1! }
    }

    private static func clock(_ time: Double) -> String {
        let minutes = Int(time) / 60, rest = time - Double(minutes * 60)
        return "\(minutes):" + (rest < 9.995 ? "0" : "") + rest.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX")))
    }

    // MARK: talking

    /// A project as JSON.
    private struct Record: Encodable {
        struct Track: Encodable { let name, title, file: String; let cleanup: Cleanup?; let peak: Double; let volume: Float; let muted, solo, heard: Bool }
        let song, split, folder: String
        let saved: Bool
        let made: Recipe?
        let music: Music?
        let loop: Loop?
        let stems: [Track]

        init(_ project: Project) {
            song = project.song; split = project.option; folder = project.folder.path; saved = project.isFile; made = project.made; music = project.music; loop = project.loop
            stems = project.stems.map { Track(name: $0.name, title: $0.title, file: $0.heard.path, cleanup: $0.cleanup, peak: $0.peak, volume: project.mix.volume($0.name),
                                              muted: project.mix.muted.contains($0.name), solo: project.mix.soloed.contains($0.name), heard: project.mix.isAudible($0.name)) }
        }
    }

    private static func printJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    private static func complain(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    private static let isTerminal = isatty(STDERR_FILENO) == 1
    /// One line that is written over again and again, only where someone is watching.
    private static func status(_ text: String) { if isTerminal { FileHandle.standardError.write(Data("\r\u{1B}[K\(text)".utf8)) } }
    private static func clearLine() { status("") }

    private static func bar(_ title: String, _ fraction: Double, _ note: String = "") {
        let full = Int(min(max(fraction, 0), 1) * 24)
        status("\(title) \(String(repeating: "█", count: full))\(String(repeating: "░", count: 24 - full)) \(Int(fraction * 100))%  \(note)")
    }

    private static func tellApp() {
        DistributedNotificationCenter.default().postNotificationName(Work.changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// Runs `action` at Control-C or a kill, so nothing is left working unseen, and then ends unless told not to.
    private static func onStop(exits: Bool = true, _ action: @escaping () -> Void) -> [DispatchSourceSignal] {
        [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { action(); if exits { clearLine(); complain("Stopped."); exit(130) } }
            source.resume()
            return source
        }
    }
}

private extension String {
    func leftPadded(to width: Int) -> String { String(repeating: " ", count: max(0, width - count)) + self }
}

/// A command's words, sorted into plain ones, options with a value, and switches.
private struct Arguments {
    private(set) var words: [String] = []
    private var values: [String: String] = [:]
    private var flags: Set<String> = []

    init(_ all: [String], values known: Set<String> = [], flags switches: Set<String> = []) throws {
        var rest = all[...], onlyWords = false
        while let word = rest.popFirst() {
            if onlyWords || !word.hasPrefix("--") { words.append(word); continue }
            if word == "--" { onlyWords = true; continue }
            let parts = word.dropFirst(2).split(separator: "=", maxSplits: 1).map(String.init), name = parts.first ?? ""
            if switches.contains(name), parts.count == 1 { flags.insert(name) }
            else if known.contains(name) {
                guard let value = parts.count == 2 ? parts[1] : rest.popFirst() else { throw CLI.Usage(message: "--\(name) needs a value.") }
                values[name] = values[name].map { $0 + "," + value } ?? value
            } else { throw CLI.Usage(message: "This command has no option \(word).") }
        }
    }

    subscript(_ name: String) -> String? { values[name] }
    func has(_ name: String) -> Bool { flags.contains(name) }
    func none() throws { if let word = words.first { throw CLI.Usage(message: "\(word) isn't needed here.") } }
    func only(_ what: String) throws -> String {
        guard words.count == 1 else { throw CLI.Usage(message: words.isEmpty ? "Name \(what)." : "Name just \(what). Put quotes around a name with spaces.") }
        return words[0]
    }
}
