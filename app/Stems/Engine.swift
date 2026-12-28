import Foundation

/// One way to split a song. The list comes from the engine script, so the app and the engine can't disagree.
nonisolated struct SplitOption: Sendable, Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let detail: String
    let family: String
    /// Processing seconds per second of audio on the Mac the engine was first timed on.
    let rate: Double
    let stems: [String]
}

nonisolated struct Stem: Sendable, Identifiable, Hashable {
    let name: String
    let url: URL
    /// Loudest moment in dBFS. A stem far below the rest is usually leakage from the others.
    var peak: Double = 0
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
    case error(String)
}

/// Where the engine lives on disk, and how to run it.
nonisolated enum Engine {
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Stems")
    static let python = support.appending(path: "engine/.venv/bin/python")
    static let models = support.appending(path: "models")
    static let log = support.appending(path: "engine.log")
    static var script: URL { Bundle.main.url(forResource: "stems_engine", withExtension: "py")! }
    static var isSetUp: Bool { FileManager.default.isExecutableFile(atPath: python.path) }

    static var uv: URL? {
        ["/opt/homebrew/bin/uv", "/usr/local/bin/uv", NSHomeDirectory() + "/.local/bin/uv", NSHomeDirectory() + "/.cargo/bin/uv"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
    }

    /// Runs a command, handing each line it prints to `line`. Returns its exit status.
    nonisolated static func run(_ tool: URL, _ arguments: [String], process: Process = Process(),
                                line: @escaping @Sendable (String) -> Void) async -> Int32 {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        process.executableURL = tool
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
        environment["PYTHONUNBUFFERED"] = "1"
        process.environment = environment
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle(forWritingAtPath: log.path)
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

    /// Builds the Python environment the engine needs: about 1 GB, once.
    nonisolated static func setUp(progress: @escaping @Sendable (String) -> Void) async -> Bool {
        guard let uv else { return false }
        let home = support.appending(path: "engine")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let venv = home.appending(path: ".venv").path
        progress("Getting Python")
        guard await run(uv, ["venv", "--python", "3.12", "--clear", venv], line: { _ in }) == 0 else { return false }
        progress("Getting the separation models' code")
        let packages = ["torch", "torchaudio", "soundfile", "numpy", "demucs",
                        "deformer @ git+https://github.com/facebookresearch/DeFormer"]
        return await run(uv, ["pip", "install", "--python", venv + "/bin/python"] + packages, line: { _ in }) == 0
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
