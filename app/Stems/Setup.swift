import AppKit
import Observation

/// Something the app downloads once. The engine script holds the same models' addresses (CHECKPOINTS).
nonisolated struct Download: Identifiable, Sendable, Hashable {
    let id: String
    let name: String
    let detail: String
    let bytes: Int64
    /// Where a model is kept. Nil for the engine.
    var file: String?

    var isInstalled: Bool {
        file.map { FileManager.default.fileExists(atPath: Engine.models.appending(path: $0).path) } ?? Engine.isSetUp
    }

    static let engine = Download(id: "engine", name: "Engine", detail: "What runs the models. Always needed.", bytes: 700_000_000)
    static let models = [
        Download(id: "htdemucs", name: "4 stems", detail: "Drums, bass, vocals and everything else, in seconds.", bytes: 84_141_911, file: "demucs/955717e8-8726e21a.th"),
        Download(id: "htdemucs_6s", name: "6 stems", detail: "Adds guitar and piano.", bytes: 54_996_327, file: "demucs/5c90dfd2-34c22ccb.th"),
        Download(id: "deformer_s", name: "12 stems", detail: "Twelve instrument families. Slow.", bytes: 184_163_829, file: "deformer_s.pt"),
        Download(id: "deformer_m", name: "12 stems, best", detail: "The larger model. Takes hours for a song.", bytes: 610_106_807, file: "deformer_m.pt"),
    ]
}

/// The welcome screen's state: what to download and how far along it is.
@Observable final class Setup {
    /// On screen: at the first start, and when asked for from the File menu.
    var isShown = !Engine.isSetUp
    /// Models to download. Those left out are downloaded the first time they are used.
    var picked = Set(Download.models.map(\.id))
    private(set) var installed: Set<String> = []
    /// Bytes so far of the download that is running.
    private(set) var running: (id: String, bytes: Int64)?
    private(set) var isRunning = false
    private(set) var problem: String?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stopped = false
    /// What this run set out to download, fixed when it starts so the bar never jumps back.
    private(set) var plan: [Download] = []

    init() { look() }

    var needsUV: Bool { !installed.contains(Download.engine.id) && Engine.uv == nil }
    var wanted: [Download] { ([.engine] + Download.models.filter { picked.contains($0.id) }).filter { !installed.contains($0.id) } }

    var total: Int64 { plan.reduce(0) { $0 + $1.bytes } }
    var done: Int64 { plan.reduce(0) { $0 + (installed.contains($1.id) ? $1.bytes : soFar($1)) } }

    /// The engine's size is an estimate, so its bar stops just short until it really is finished.
    private func soFar(_ item: Download) -> Int64 { running?.id == item.id ? min(running?.bytes ?? 0, item.bytes * 98 / 100) : 0 }
    func fraction(_ item: Download) -> Double { Double(soFar(item)) / Double(item.bytes) }

    func look() { installed = Set(([.engine] + Download.models).filter(\.isInstalled).map(\.id)) }

    func start() async {
        guard !isRunning else { return }
        problem = nil; stopped = false; isRunning = true
        plan = wanted
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Downloading models")
        defer { ProcessInfo.processInfo.endActivity(awake); isRunning = false; running = nil; process = nil; look() }
        for item in plan {
            let process = Process()
            self.process = process
            running = (item.id, 0)
            let ok = await fetch(item, process: process)
            look()
            if stopped { return }
            guard ok, installed.contains(item.id) else {
                problem = "\(item.name) didn't download. Check the internet connection and try again. Details are in \(Engine.log.path)."
                return
            }
        }
    }

    func stop() {
        stopped = true
        if let process, process.isRunning { process.terminate() }
    }

    private func fetch(_ item: Download, process: Process) async -> Bool {
        let report: @Sendable (Int64) -> Void = { bytes in
            Task { @MainActor in if self.running?.id == item.id { self.running = (item.id, max(bytes, self.running?.bytes ?? 0)) } }
        }
        if item.file == nil { return await Engine.setUp(process: process, progress: report) }
        return await Engine.run(Engine.python, [Engine.script.path, "fetch", "--model", item.id, "--models", Engine.models.path], process: process) { line in
            if case .download(let done, _) = Engine.parse(line) { report(Int64(done)) }
        } == 0
    }
}
