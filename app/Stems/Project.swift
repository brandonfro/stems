import Foundation

/// How the stems are set against each other: fader positions (0 to 1, for those moved off full), mutes and solos.
nonisolated struct Mix: Sendable, Hashable, Codable {
    var volumes: [String: Float] = [:]
    var muted: Set<String> = []
    var soloed: Set<String> = []
}

/// The stretch of the song that repeats, in seconds.
nonisolated struct Loop: Sendable, Hashable, Codable {
    var start: Double
    var end: Double
    var isOn = true
    static let shortest = 0.25
}

/// How a split was made, kept with it so it still says so if the options change.
nonisolated struct Recipe: Sendable, Hashable, Codable {
    var option: String
    var model: String
    /// How much each window overlaps the next, 0 to 1.
    var overlap: Double
    var summary: String { "\(model), \(Int((overlap * 100).rounded()))% overlap" }
}

/// A finished split. Its stems stay in `~/Music/Stems/<song>/<option>`, with a small `project.json` beside them, so
/// it can be opened again without splitting.
nonisolated struct Project: Sendable, Identifiable, Hashable {
    let folder: URL
    /// The audio it was split from, when that is known.
    var source: URL?
    var stems: [Stem]
    var mix = Mix()
    var loop: Loop?
    var made: Recipe?
    var saved: Date = .distantPast

    /// The path, since the same folder's URL can come with or without a trailing slash.
    var id: String { folder.path }
    var song: String { folder.deletingLastPathComponent().lastPathComponent }
    var option: String { folder.lastPathComponent }

    private struct File: Codable {
        struct Entry: Codable { var name: String; var peak: Double }
        var source: String?
        var stems: [Entry]
        var mix: Mix?
        var loop: Loop?
        var made: Recipe?
    }

    private static let fileName = "project.json"

    /// Writes the project beside its stems. Stems are stored by name, so the folder can be moved or renamed.
    func write() {
        let file = File(source: source?.path, stems: stems.map { .init(name: $0.name, peak: $0.peak) }, mix: mix, loop: loop, made: made)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(file).write(to: folder.appending(path: Self.fileName), options: .atomic)
    }

    /// Notes how it was made on a split from before that was kept, without changing its place in the list.
    mutating func note(_ recipe: Recipe) {
        made = recipe
        write()
        try? FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: folder.appending(path: Self.fileName).path)
    }

    /// Copies the projects that come inside the app into the library, once each: one put in the Trash stays gone.
    static func unpack(into library: URL) {
        let files = FileManager.default
        guard let baked = Bundle.main.resourceURL?.appending(path: "Baked"), files.fileExists(atPath: baked.path) else { return }
        let record = library.appending(path: ".baked")
        var done = Set(((try? String(contentsOf: record, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
        for project in all(in: baked) {
            let name = project.song + "/" + project.option
            guard !done.contains(name) else { continue }
            let target = library.appending(path: name)
            if !files.fileExists(atPath: target.path) {
                do {
                    try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try files.copyItem(at: project.folder, to: target)
                } catch {
                    try? files.removeItem(at: target)
                    continue
                }
            }
            done.insert(name)
        }
        try? files.createDirectory(at: library, withIntermediateDirectories: true)
        try? done.sorted().joined(separator: "\n").write(to: record, atomically: true, encoding: .utf8)
    }

    /// Every split in the library, newest first. A folder of stems with no `project.json` still counts.
    static func all(in library: URL) -> [Project] {
        let files = FileManager.default
        func folders(in url: URL) -> [URL] {
            ((try? files.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                             options: .skipsHiddenFiles)) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        return folders(in: library).flatMap(folders).compactMap { folder -> Project? in
            let record = folder.appending(path: fileName)
            var project = Project(folder: folder, stems: [])
            if let data = try? Data(contentsOf: record), let file = try? JSONDecoder().decode(File.self, from: data) {
                project.source = file.source.map { URL(filePath: $0) }
                project.mix = file.mix ?? Mix()
                project.loop = file.loop
                project.made = file.made
                project.stems = file.stems.map { Stem(name: $0.name, url: folder.appending(path: $0.name + ".wav"), peak: $0.peak) }
                    .filter { files.fileExists(atPath: $0.url.path) }
            } else {
                project.stems = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.pathExtension.lowercased() == "wav" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                    .map { Stem(name: $0.deletingPathExtension().lastPathComponent, url: $0) }
            }
            guard !project.stems.isEmpty else { return nil }
            let dated = files.fileExists(atPath: record.path) ? record : folder
            project.saved = (try? dated.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return project
        }
        .sorted { $0.saved > $1.saved }
    }
}
