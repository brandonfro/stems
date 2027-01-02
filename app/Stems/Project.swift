import Foundation
import UniformTypeIdentifiers

extension UTType {
    nonisolated static let stemsProject = UTType(exportedAs: "org.froeh.stems.project")
}

/// How the stems are set against each other: fader positions (0 to 1, for those moved off full), mutes and solos.
nonisolated struct Mix: Sendable, Hashable, Codable {
    var volumes: [String: Float] = [:]
    var muted: Set<String> = []
    var soloed: Set<String> = []

    /// Mute and solo work as they do in Logic: any soloed stem silences the rest, and a muted stem stays silent.
    func isAudible(_ name: String) -> Bool { !muted.contains(name) && (soloed.isEmpty || soloed.contains(name)) }
    func volume(_ name: String) -> Float { volumes[name] ?? 1 }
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
    /// Whether the song was brought up to full level first. Nil for no, and in projects from before that was possible.
    var normalized: Bool?
    var summary: String { "\(model), \(Int((overlap * 100).rounded()))% overlap" + (normalized == true ? ", normalized" : "") }
}

/// A finished split. Its stems stay in `~/Music/Stems/<song>/<option>`, with a small `project.json` beside them, so
/// it can be opened again without splitting. A .stem file holds the same things, in a folder that Finder shows as one file.
/// A song's tempo and key, as the engine measured them from its stems.
nonisolated struct Music: Sendable, Hashable, Codable {
    /// Beats a minute: to a hundredth when the song holds its tempo, and its average when it doesn't.
    var bpm: Double?
    var steady = false
    /// The slowest and fastest 20 seconds of the song.
    var low: Double?, high: Double?
    var beatsPerBar: Int?
    /// As in "F major".
    var key: String?
    /// The key that fits nearly as well, when one does.
    var also: String?

    var tempo: String? {
        guard let bpm else { return nil }
        return steady ? bpm.formatted(.number.precision(.fractionLength(0...2))) + " BPM" : "about \(Int(bpm.rounded())) BPM"
    }
    /// For the line under a song's name.
    var summary: String { [tempo, key].compactMap(\.self).joined(separator: ", ") }
    /// Everything that was measured, in sentences.
    var details: String {
        var lines: [String] = []
        if let bpm, let tempo {
            if steady { lines.append("Tempo: \(tempo)") }
            else if let low, let high { lines.append("Tempo: \(tempo). It moves between \(low.formatted()) and \(high.formatted()), averaging \(bpm.formatted()).") }
            else { lines.append("Tempo: \(tempo)") }
        }
        if let beatsPerBar { lines.append("\(beatsPerBar) beats to the bar") }
        if let key { lines.append("Key: \(key)" + (also.map { ". \($0) fits nearly as well." } ?? "")) }
        return lines.isEmpty ? "No tempo or key was found." : lines.joined(separator: "\n")
    }
}

nonisolated struct Project: Sendable, Identifiable, Hashable {
    var folder: URL
    /// The audio it was split from, when that is known.
    var source: URL?
    var stems: [Stem]
    var mix = Mix()
    var loop: Loop?
    var made: Recipe?
    /// Nil until it has been measured.
    var music: Music?
    var saved: Date = .distantPast
    /// The option's name, kept in a .stem file. A split in the library has it as its folder's name.
    var optionName: String?

    /// The path, since the same folder's URL can come with or without a trailing slash.
    var id: String { folder.path }
    /// Whether it is a .stem file rather than a split in the library.
    var isFile: Bool { folder.pathExtension.lowercased() == Self.fileExtension }
    var song: String { isFile ? folder.deletingPathExtension().lastPathComponent : folder.deletingLastPathComponent().lastPathComponent }
    var option: String { isFile ? optionName ?? "\(stems.count) stems" : folder.lastPathComponent }

    fileprivate struct File: Codable {
        struct Entry: Codable { var name: String; var peak: Double; var cleanup: Cleanup? }
        var source: String?
        var stems: [Entry]
        var mix: Mix?
        var loop: Loop?
        var made: Recipe?
        var music: Music?
        var option: String?
    }

    static let fileExtension = "stem"
    fileprivate static let fileName = "project.json"

    /// Writes the project beside its stems. Stems are stored by name, so the folder can be moved or renamed.
    func write() throws {
        let file = File(source: source?.path, stems: stems.map { .init(name: $0.name, peak: $0.peak, cleanup: $0.cleanup) }, mix: mix, loop: loop, made: made, music: music, option: isFile ? optionName : nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(file).write(to: folder.appending(path: Self.fileName), options: .atomic)
    }

    /// Notes how it was made on a split from before that was kept, without changing its place in the list.
    mutating func note(_ recipe: Recipe) {
        made = recipe
        try? write()
        try? FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: folder.appending(path: Self.fileName).path)
    }

    /// Notes the tempo and key, without changing its place in the list.
    mutating func note(_ measured: Music) {
        music = measured
        try? write()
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
        func folders(in url: URL) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                                           options: .skipsHiddenFiles)) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.pathExtension.lowercased() != fileExtension }
        }
        return folders(in: library).flatMap(folders).compactMap { Project(at: $0) }.sorted { $0.saved > $1.saved }
    }
}

nonisolated extension Project {
    /// Reads a split's folder or a .stem file. Nil when there are no stems in it.
    init?(at folder: URL) {
        let files = FileManager.default
        let record = folder.appending(path: Self.fileName)
        self.init(folder: folder, stems: [])
        if let data = try? Data(contentsOf: record), let file = try? JSONDecoder().decode(File.self, from: data) {
            source = file.source.map { URL(filePath: $0) }
            mix = file.mix ?? Mix()
            loop = file.loop
            made = file.made
            music = file.music
            optionName = file.option
            stems = file.stems.map { Stem(name: $0.name, url: folder.appending(path: $0.name + ".wav"), peak: $0.peak, cleanup: $0.cleanup) }
                .filter { files.fileExists(atPath: $0.url.path) }
            for index in stems.indices where !files.fileExists(atPath: stems[index].heard.path) { stems[index].cleanup = nil }
        } else {
            stems = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "wav" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .map { Stem(name: $0.deletingPathExtension().lastPathComponent, url: $0) }
        }
        guard !stems.isEmpty else { return nil }
        let dated = files.fileExists(atPath: record.path) ? record : folder
        saved = (try? dated.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    // MARK: .stem files

    /// Puts a copy of the project in a .stem file, replacing one that is there, and returns that copy. It is put together
    /// to one side first, so a copy that fails leaves nothing half done. On the same disk the stems take no extra room.
    func copied(to file: URL) throws -> Project {
        let files = FileManager.default
        let aside = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
        defer { try? files.removeItem(at: aside) }
        var copy = self
        copy.optionName = option
        copy.folder = aside.appending(path: file.lastPathComponent)
        try files.createDirectory(at: copy.folder, withIntermediateDirectories: true)
        for stem in stems { try files.copyItem(at: stem.url, to: copy.folder.appending(path: stem.name + ".wav")) }
        let cleaned = stems.filter { $0.cleanup != nil }
        if !cleaned.isEmpty { try files.createDirectory(at: copy.folder.appending(path: "cleaned"), withIntermediateDirectories: false) }
        for stem in cleaned { try files.copyItem(at: stem.cleaned, to: copy.folder.appending(path: "cleaned/" + stem.name + ".wav")) }
        try copy.write()
        if files.fileExists(atPath: file.path) { _ = try files.replaceItemAt(file, withItemAt: copy.folder) }
        else { try files.moveItem(at: copy.folder, to: file) }
        guard let saved = Project(at: file) else { throw CocoaError(.fileReadCorruptFile) }
        return saved
    }

    /// The .stem files saved or opened on this Mac, newest first. They are remembered by bookmark, so one that is moved or
    /// renamed is still found; one in the Trash, or on a disk that isn't connected, is left out.
    static func opened(in library: URL) -> [Project] {
        var seen: Set<String> = []
        return bookmarks(in: library).compactMap(resolve).filter { seen.insert($0.path).inserted }.compactMap { Project(at: $0) }
            .sorted { $0.saved > $1.saved }
    }

    /// Adds a file to that list. Returns where it is, spelled as the list spells it.
    static func remember(_ file: URL, in library: URL) -> URL {
        guard let bookmark = try? file.bookmarkData() else { return file }
        let place = resolve(bookmark) ?? file
        keep(bookmarks(in: library).filter { resolve($0)?.path != place.path } + [bookmark], in: library)
        return place
    }

    static func forget(_ file: URL, in library: URL) {
        keep(bookmarks(in: library).filter { resolve($0)?.path != file.path }, in: library)
    }

    private static func bookmarks(in library: URL) -> [Data] {
        (try? JSONDecoder().decode([Data].self, from: Data(contentsOf: library.appending(path: ".opened")))) ?? []
    }

    private static func keep(_ bookmarks: [Data], in library: URL) {
        try? FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try? JSONEncoder().encode(bookmarks).write(to: library.appending(path: ".opened"), options: .atomic)
    }

    private static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
              !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) else { return nil }
        return url.standardizedFileURL
    }
}
