import Foundation

/// How a stem is cleaned up: one of EasyAudio's presets, and the controls moved off it.
nonisolated struct Cleanup: Sendable, Hashable, Codable {
    var preset: String
    var changes: [String: Float] = [:]

    /// Stands for settings chosen by what the stem holds.
    static let automatic = Cleanup(preset: "Automatic")
    var isAutomatic: Bool { preset == Self.automatic.preset }

    /// The settings to run for a stem. Measured on a quick 4-stem split of known parts (2026-12-30): the gentle preset leaves drums,
    /// bass and the rest as close to the truth as they were, and the stronger ones take music out of them. Vocals gain from more.
    func settled(for stem: String) -> Cleanup {
        guard isAutomatic else { return self }
        return stem == "vocals" ? Cleanup(preset: "Stem Cleanup", changes: ["mix": 0.5]) : Cleanup(preset: "Full Mix Gentle")
    }

    var summary: String { preset + (changes.isEmpty ? "" : ", adjusted") }
}

/// EasyAudio, built into the app as a program of its own (see `cleaner`).
nonisolated enum Cleaner {
    struct Control: Decodable, Sendable, Identifiable, Hashable {
        let id, name, group, unit: String
        let least, most, step, skew, standard: Float
        let choices: [String]
        let isSwitch: Bool

        /// Where a value sits on its slider, 0 to 1, and back. Frequencies and times are spread so the low end has room.
        func place(_ value: Float) -> Float { pow(min(max((value - least) / (most - least), 0), 1), skew) }
        func value(at place: Float) -> Float {
            let value = least + (most - least) * pow(min(max(place, 0), 1), 1 / skew)
            return step > 0 ? min(most, least + ((value - least) / step).rounded() * step) : value
        }

        func text(_ value: Float) -> String {
            if isSwitch { return value > 0.5 ? "On" : "Off" }
            if !choices.isEmpty { return choices[min(max(Int(value.rounded()), 0), choices.count - 1)] }
            switch unit {
            case "%": return "\(Int((value * 100).rounded()))%"
            case "dB": return String(format: "%.1f dB", value)
            case "Hz": return value >= 1000 ? String(format: "%.2f kHz", value / 1000) : String(format: most <= 10 ? "%.2f Hz" : "%.0f Hz", value)
            case "ms": return String(format: value < 10 ? "%.1f ms" : "%.0f ms", value)
            case "ratio": return String(format: "%.1f:1", value)
            default: return String(format: "%.2f", value)
            }
        }
    }

    struct Preset: Decodable, Sendable, Hashable {
        let name: String
        let values: [String: Float]
    }

    struct Catalog: Decodable, Sendable {
        let controls: [Control]
        let presets: [Preset]
        var groups: [String] {
            ["Clean", "De-Click", "Restore", "Motion", "Shaper", "Shaper, Low", "Shaper, Mid", "Shaper, High", "Stereo", "Mid EQ", "Side EQ", "Level"]
                .filter { name in controls.contains { $0.group == name } }
        }
        /// What a control is set to: moved by hand, or by the preset, or as it comes.
        func value(_ control: Control, in cleanup: Cleanup) -> Float {
            cleanup.changes[control.id] ?? presets.first { $0.name == cleanup.preset }?.values[control.id] ?? control.standard
        }
    }

    private static let tool = Bundle.main.url(forAuxiliaryExecutable: "easyaudio")

    static func catalog() async -> Catalog? {
        guard let tool else { return nil }
        let lines = Lines()
        _ = await Engine.run(tool, ["describe"], logs: false) { lines.add($0) }
        return try? JSONDecoder().decode(Catalog.self, from: Data(lines.all.joined().utf8))
    }

    /// Writes a cleaned copy of a stem, or with `removed`, only what cleaning takes out. The stem itself is never changed.
    static func render(_ stem: Stem, _ cleanup: Cleanup, to file: URL, removed: Bool, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let tool else { throw Work.Failure("The cleaner is missing from the app.") }
        let settings = cleanup.settled(for: stem.name), process = Process(), lines = Lines()
        let words = ["clean", "--in", stem.url.path, "--out", file.path, "--preset", settings.preset] + (removed ? ["--removed"] : [])
            + settings.changes.sorted { $0.key < $1.key }.flatMap { ["--set", "\($0.key)=\($0.value)"] }
        let status = await withTaskCancellationHandler {
            Task.isCancelled ? 1 : await Engine.run(tool, words, process: process, logs: false) { line in
                guard let said = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return }
                if let done = said["progress"] as? Double { progress(done) }
                if let error = said["error"] as? String { lines.add(error) }
            }
        } onCancel: { if process.isRunning { process.terminate() } }
        try Task.checkCancellation()
        guard status == 0 else { throw Work.Failure("\(stem.title) couldn't be cleaned up. " + (lines.all.last ?? "The cleaner stopped.")) }
    }

    /// Cleans several stems at once and calls `update` with how far along they are together. Nothing is put in place until all are done.
    /// Each lands in the folder `place` gives for it.
    static func render(_ jobs: [(stem: Stem, cleanup: Cleanup)], removed: Bool = false, to place: @escaping @Sendable (Stem) -> URL,
                       update: @escaping @Sendable (Double) -> Void) async throws {
        guard let first = jobs.first else { return }
        let files = FileManager.default
        let aside = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: place(first.stem).deletingLastPathComponent().deletingLastPathComponent(), create: true)
        defer { try? files.removeItem(at: aside) }
        let tally = Tally(jobs.count, update)
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Each holds its whole stem in memory and keeps one core busy.
            let together = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
            for (index, job) in jobs.enumerated() {
                if index >= together { try await group.next() }
                group.addTask {
                    try await render(job.stem, job.cleanup, to: aside.appending(path: job.stem.name + ".wav"), removed: removed) { tally.set(index, $0) }
                }
            }
            try await group.waitForAll()
        }
        for job in jobs {
            let target = place(job.stem), folder = target.deletingLastPathComponent()
            // Not with the folders above it: a project that was moved meanwhile isn't made anew where it was.
            if !files.fileExists(atPath: folder.path) { try files.createDirectory(at: folder, withIntermediateDirectories: false) }
            let made = aside.appending(path: job.stem.name + ".wav")
            if files.fileExists(atPath: target.path) { _ = try files.replaceItemAt(target, withItemAt: made) } else { try files.moveItem(at: made, to: target) }
        }
    }

    private final class Tally: @unchecked Sendable {
        private let lock = NSLock(), update: @Sendable (Double) -> Void
        private var parts: [Double]
        init(_ count: Int, _ update: @escaping @Sendable (Double) -> Void) { parts = Array(repeating: 0, count: count); self.update = update }
        func set(_ index: Int, _ value: Double) {
            let whole = lock.withLock { parts[index] = value; return parts.reduce(0, +) / Double(parts.count) }
            update(whole)
        }
    }
}

/// A fader's level in decibels, to one decimal place.
nonisolated enum Decibels {
    static func text(_ volume: Float) -> String {
        guard volume > 0.00001 else { return "-∞ dB" }
        let value = (200 * log10(volume)).rounded() / 10
        return String(format: "%.1f dB", value == 0 ? 0 : value)       // never "-0.0"
    }

    /// The fader for something typed: "-3.5", "−3.5 dB" or "-inf". Nil when it isn't a level. Above 0 is as far as the fader goes.
    static func volume(_ text: String) -> Float? {
        let plain = text.lowercased().replacingOccurrences(of: "db", with: "").replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        if ["-∞", "-inf"].contains(plain) { return 0 }
        guard let value = Float(plain), value.isFinite else { return nil }
        return min(1, pow(10, value / 20))
    }
}
