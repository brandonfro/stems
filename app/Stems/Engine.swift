import Foundation

/// One way to split a song. The list comes from the engine script, so the app and the engine can't disagree.
nonisolated struct SplitOption: Sendable, Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let detail: String
    let family: String
    /// Processing seconds per second of audio at the overlap below, on the Mac the engine was first timed on.
    let rate: Double
    let stems: [String]
    let modelName: String
    /// How much each window overlaps the next unless it is changed.
    let overlap: Double
    func recipe(overlap: Double, normalized: Bool = false) -> Recipe {
        Recipe(option: id, model: modelName, overlap: overlap, normalized: normalized ? true : nil)
    }
    /// What a split is called, and its folder: it says what differs from the usual, so splits don't replace each other.
    func title(overlap: Double, normalized: Bool) -> String {
        name + (overlap == self.overlap ? "" : ", \(Int((overlap * 100).rounded()))% overlap") + (normalized ? ", normalized" : "")
    }
}

nonisolated struct Stem: Sendable, Identifiable, Hashable {
    let name: String
    let url: URL
    /// Loudest moment in dBFS. A stem far below the rest is usually leakage from the others.
    var peak: Double = 0
    /// How it was cleaned up, when it has been. The cleaned copy sits beside the original, which is kept.
    var cleanup: Cleanup?
    var cleaned: URL { url.deletingLastPathComponent().appending(path: "cleaned").appending(path: url.lastPathComponent) }
    /// The file that is played and exported.
    var heard: URL { cleanup == nil ? url : cleaned }
    var id: String { name }
    var isQuiet: Bool { peak < -30 }

    /// "ac_guitar" reads as "Acoustic guitar".
    var title: String {
        let names = ["ac_guitar": "Acoustic guitar", "e_guitar": "Electric guitar", "pitched_perc": "Pitched percussion",
                     "sfx": "Effects", "other": "Everything else"]
        return names[name] ?? name.prefix(1).uppercased() + name.dropFirst()
    }
}

nonisolated enum EngineEvent: Sendable {
    case download(done: Int, of: Int)
    case loading
    case start(windows: Int)
    case window(done: Int, of: Int, seconds: Double)
    case done(stems: [Stem], splitSeconds: Double, audioSeconds: Double)
    /// A stem's notes were written as MIDI.
    case midi(notes: Int, bpm: Double?)
    case measured(Music)
    case error(String)
}

/// Where the engine lives on disk, and how to run it.
nonisolated enum Engine {
    static let support = debugFolder("support") ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Stems")
    /// The engine and models that come inside the app (see prepare.sh). A build without them downloads its own into `support`.
    private static let inside = Bundle.main.resourceURL?.appending(path: "engine").path ?? ""
    static let isInside = FileManager.default.isExecutableFile(atPath: inside + "/python/bin/python3.12")
    static let python = isInside ? URL(filePath: inside + "/python/bin/python3.12") : support.appending(path: "engine/.venv/bin/python")
    static let models = isInside ? URL(filePath: inside + "/models") : support.appending(path: "models")
    /// The command keeps its own, since the app can be splitting at the same time.
    static let log = support.appending(path: CLI.isRunning ? "command.log" : "engine.log")

    /// A folder given on the command line, so a debug build can be tried without touching the real one: -support <path>, -library <path>.
    /// The command takes them as STEMS_SUPPORT and STEMS_LIBRARY.
    static func debugFolder(_ name: String) -> URL? {
        #if DEBUG
        (UserDefaults.standard.string(forKey: name) ?? ProcessInfo.processInfo.environment["STEMS_" + name.uppercased()]).map { URL(filePath: $0) }
        #else
        nil
        #endif
    }

    static var script: URL { Bundle.main.url(forResource: "stems_engine", withExtension: "py")! }
    /// There while the engine is being built, so one cut short (by quitting, or a crash) never looks finished.
    private static let unfinished = support.appending(path: "engine/.unfinished")
    static var isSetUp: Bool { isInside || FileManager.default.isExecutableFile(atPath: python.path) && !FileManager.default.fileExists(atPath: unfinished.path) }

    static var uv: URL? {
        [Bundle.main.url(forAuxiliaryExecutable: "uv")?.path ?? "", "/opt/homebrew/bin/uv", "/usr/local/bin/uv", NSHomeDirectory() + "/.local/bin/uv", NSHomeDirectory() + "/.cargo/bin/uv"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
    }

    /// Runs a command, handing each line it prints to `line`. Returns its exit status.
    nonisolated static func run(_ tool: URL, _ arguments: [String], process: Process = Process(),
                                environment extra: [String: String] = [:], logs: Bool = true, line: @escaping @Sendable (String) -> Void) async -> Int32 {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        if logs { FileManager.default.createFile(atPath: log.path, contents: nil) }
        process.executableURL = tool
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
        environment["PYTHONUNBUFFERED"] = "1"
        environment["PYTHONDONTWRITEBYTECODE"] = "1"       // nothing may change inside the app
        environment["STEMS_NEURAL"] = support.appending(path: "models/neural").path
        process.environment = environment.merging(extra) { $1 }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = logs ? FileHandle(forWritingAtPath: log.path) : FileHandle.nullDevice
        return await withCheckedContinuation { done in
            let reader = Task.detached {
                do { for try await text in out.fileHandleForReading.bytes.lines { line(text) } } catch {}
            }
            process.terminationHandler = { finished in
                Task { await reader.value; done.resume(returning: finished.terminationStatus) }
            }
            do { try process.run() } catch { reader.cancel(); done.resume(returning: -1) }
        }
    }

    /// Builds the Python environment the engine needs, once. `progress` gets the bytes on disk so far.
    nonisolated static func setUp(process: Process, progress: @escaping @Sendable (Int64) -> Void) async -> Bool {
        guard let uv else { return false }
        let home = support.appending(path: "engine"), venv = home.appending(path: ".venv"), cache = home.appending(path: ".cache")
        let files = FileManager.default
        try? files.createDirectory(at: home, withIntermediateDirectories: true)
        guard files.createFile(atPath: unfinished.path, contents: nil) else { return false }
        // uv prints no figures an app can read, so its progress is how much its own cache has grown.
        let watcher = Task.detached {
            while !Task.isCancelled {
                progress(size(of: cache))
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { watcher.cancel(); try? files.removeItem(at: cache) }
        guard let packages = Bundle.main.url(forResource: "requirements", withExtension: "txt") else { return false }
        // One process for both steps, so stopping it stops the setup.
        let steps = #""$1" venv --managed-python --python 3.12 --clear "$2" && exec "$1" pip install --python "$2/bin/python" "${@:3}""#
        let status = await run(URL(filePath: "/bin/bash"), ["-c", steps, "setup", uv.path, venv.path, "-r", packages.path], process: process,
                               environment: ["UV_CACHE_DIR": cache.path, "UV_PYTHON_INSTALL_DIR": home.appending(path: "python").path]) { _ in }
        try? files.removeItem(at: status == 0 ? unfinished : venv)
        return status == 0
    }

    private static func size(of folder: URL) -> Int64 {
        var total: Int64 = 0
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        while let file = files?.nextObject() as? URL { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    nonisolated static func options() async -> [SplitOption] {
        let lines = Lines()
        _ = await run(python, [script.path, "options"]) { lines.add($0) }
        return (try? JSONDecoder().decode([SplitOption].self, from: Data(lines.all.joined().utf8))) ?? []
    }

    nonisolated static func parse(_ line: String) -> EngineEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let event = object["event"] as? String else { return nil }
        switch event {
        case "download": return .download(done: object["done"] as? Int ?? 0, of: object["of"] as? Int ?? 0)
        case "loading": return .loading
        case "start": return .start(windows: object["windows"] as? Int ?? 0)
        case "window": return .window(done: object["done"] as? Int ?? 0, of: object["of"] as? Int ?? 1, seconds: object["seconds"] as? Double ?? 0)
        case "done":
            let stems = (object["stems"] as? [[String: Any]] ?? []).compactMap { stem -> Stem? in
                guard let name = stem["name"] as? String, let path = stem["path"] as? String else { return nil }
                return Stem(name: name, url: URL(filePath: path), peak: stem["peak_db"] as? Double ?? 0)
            }
            return .done(stems: stems, splitSeconds: object["split_seconds"] as? Double ?? 0, audioSeconds: object["audio_seconds"] as? Double ?? 0)
        case "midi": return .midi(notes: object["notes"] as? Int ?? 0, bpm: object["bpm"] as? Double)
        case "measured":
            return .measured(Music(bpm: object["bpm"] as? Double, steady: object["steady"] as? Bool ?? false, low: object["low"] as? Double, high: object["high"] as? Double,
                                   beatsPerBar: object["beats_per_bar"] as? Int, key: object["key"] as? String, also: object["also"] as? String))
        case "error": return .error(object["message"] as? String ?? "The engine stopped.")
        default: return nil
        }
    }
}

/// Lines collected from another thread.
nonisolated final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    nonisolated init() {}
    nonisolated func add(_ line: String) { lock.withLock { lines.append(line) } }
    nonisolated var all: [String] { lock.withLock { lines } }
}
