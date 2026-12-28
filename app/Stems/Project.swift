import Foundation

/// How the stems are set against each other: fader positions (0 to 1, for those moved off full), mutes and solos.
nonisolated struct Mix: Sendable, Hashable, Codable {
    var volumes: [String: Float] = [:]
    var muted: Set<String> = []
    var soloed: Set<String> = []
}

/// A finished split. Its stems stay in `~/Music/Stems/<song>/<option>`, with a small `project.json` beside them, so
/// it can be opened again without splitting.
nonisolated struct Project: Sendable, Identifiable, Hashable {
    let folder: URL
    /// The audio it was split from, when that is known.
    var source: URL?
    var stems: [Stem]
    var mix = Mix()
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
    }

    private static let fileName = "project.json"

    /// Writes the project beside its stems. Stems are stored by name, so the folder can be moved or renamed.
    func write() {
        let file = File(source: source?.path, stems: stems.map { .init(name: $0.name, peak: $0.peak) }, mix: mix)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(file).write(to: folder.appending(path: Self.fileName), options: .atomic)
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
