import AVFoundation
import AppKit

/// A Live set with every stem on its own audio track. Live only reads its own sets, so this one is made from the empty
/// set inside the copy of Live on this Mac: its audio track is repeated once for each stem, with the stem as a clip at zero.
nonisolated enum AbletonSession {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.ableton.live") }

    /// Writes the set. Clips play at their own speed (unwarped), and the set takes the song's tempo so Live's grid falls on its beats.
    static func write(to file: URL, tracks: [(title: String, url: URL, volume: Float, audible: Bool)], bpm: Double?) throws {
        guard let app else { throw Failure("Ableton Live isn't on this Mac. A Live set is made from the empty one inside Live.") }
        let template = app.appending(path: "Contents/App-Resources/Builtin/Templates/DefaultLiveSet.als")
        guard FileManager.default.fileExists(atPath: template.path) else { throw Failure("This copy of Live has no empty set to start from.") }
        let empty = String(decoding: try gzip(["-dc", template.path]), as: UTF8.self)
        let xml = try set(from: empty, tracks: tracks, bpm: bpm)
        let plain = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".xml")
        defer { try? FileManager.default.removeItem(at: plain) }
        try xml.write(to: plain, atomically: true, encoding: .utf8)
        try gzip(["-c", plain.path]).write(to: file, options: .atomic)
    }

    /// The empty set's XML with its own tracks replaced by one audio track for each stem.
    static func set(from empty: String, tracks: [(title: String, url: URL, volume: Float, audible: Bool)], bpm: Double?) throws -> String {
        let odd = Failure("This copy of Live keeps its empty set in a form Stems doesn't know.")
        guard let start = empty.range(of: "<AudioTrack "), let end = empty.range(of: "</AudioTrack>", range: start.upperBound..<empty.endIndex),
              let list = empty.range(of: "<Tracks>"), let returns = empty.range(of: "<ReturnTrack ", range: end.upperBound..<empty.endIndex),
              let counter = empty.firstMatch(of: /<NextPointeeId Value="(\d+)"/), var next = Int(counter.1) else { throw odd }
        let model = String(empty[start.lowerBound..<end.upperBound])
        // The line break and tabs in front of a track.
        let lead = String(empty[(empty[..<start.lowerBound].lastIndex(of: "\n") ?? start.lowerBound)..<start.lowerBound])
        var id = (empty.matches(of: /<(?:Return|Audio|Midi|Group)Track Id="(\d+)"/).compactMap { Int($0.1) }.max() ?? 0) + 1
        let tempo = bpm ?? 120

        var made = ""
        for (index, track) in tracks.enumerated() {
            var xml = model
            xml.replace(/<AudioTrack Id="\d+"/, with: "<AudioTrack Id=\"\(id)\"", maxReplacements: 1)
            id += 1
            // Everything that can be automated has a number of its own across the whole set.
            xml.replace(/<(\w*Target|Pointee) Id="\d+"/) { match in
                next += 1
                return "<\(match.1) Id=\"\(next - 1)\""
            }
            let name = escape(track.title), color = index % 14
            xml.replace(/<EffectiveName Value="[^"]*" \/>/, with: "<EffectiveName Value=\"\(name)\" />", maxReplacements: 1)
            xml.replace(/<UserName Value="[^"]*" \/>/, with: "<UserName Value=\"\(name)\" />", maxReplacements: 1)
            xml.replace(/<Color Value="\d+" \/>/, with: "<Color Value=\"\(color)\" />", maxReplacements: 1)
            try setManual(in: &xml, after: "<Volume>", to: "\(max(0.0003, Double(track.volume)))", or: odd)
            try setManual(in: &xml, after: "<Speaker>", to: track.audible ? "true" : "false", or: odd)
            guard let lane = xml.range(of: "<ArrangerAutomation>"), let events = xml.range(of: "<Events />", range: lane.upperBound..<xml.endIndex) else { throw odd }
            xml.replaceSubrange(events, with: "<Events>" + (try clip(track.url, name: name, color: color, take: index + 1, tempo: tempo)) + "</Events>")
            made += lead + xml
        }
        var out = String(empty[..<list.upperBound]) + made + lead + String(empty[returns.lowerBound...])
        out.replace(/<NextPointeeId Value="\d+"/, with: "<NextPointeeId Value=\"\(next + 1)\"", maxReplacements: 1)
        if bpm != nil { try setManual(in: &out, after: "<Tempo>", to: "\(tempo)", or: odd) }
        return out
    }

    /// Sets the first Manual value after a tag: a track's volume (1 is 0 dB) or its on switch, or the set's tempo.
    private static func setManual(in xml: inout String, after tag: String, to value: String, or odd: Failure) throws {
        guard let from = xml.range(of: tag), let manual = xml[from.upperBound...].firstMatch(of: /<Manual Value="[^"]*" \/>/) else { throw odd }
        xml.replaceSubrange(manual.range, with: "<Manual Value=\"\(value)\" />")
    }

    /// One stem as a clip from zero, playing at its own speed. An unwarped clip's place is in beats and its length in seconds.
    private static func clip(_ url: URL, name: String, color: Int, take: Int, tempo: Double) throws -> String {
        let file = try AVAudioFile(forReading: url)
        let frames = file.length, rate = file.fileFormat.sampleRate, seconds = Double(frames) / rate
        let facts = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (facts[.size] as? NSNumber)?.int64Value ?? 0, changed = Int((facts[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        return """
        <AudioClip Id="0" Time="0"><LomId Value="0" /><LomIdView Value="0" /><CurrentStart Value="0" /><CurrentEnd Value="\(seconds * tempo / 60)" />
        <Loop><LoopStart Value="0" /><LoopEnd Value="\(seconds)" /><StartRelative Value="0" /><LoopOn Value="false" /><OutMarker Value="\(seconds)" /><HiddenLoopStart Value="0" /><HiddenLoopEnd Value="\(seconds)" /></Loop>
        <Name Value="\(name)" /><Annotation Value="" /><Color Value="\(color)" /><LaunchMode Value="0" /><LaunchQuantisation Value="0" />
        <TimeSignature><TimeSignatures><RemoteableTimeSignature Id="0"><Numerator Value="4" /><Denominator Value="4" /><Time Value="0" /></RemoteableTimeSignature></TimeSignatures></TimeSignature>
        <Envelopes><Envelopes /></Envelopes><ScrollerTimePreserver><LeftTime Value="0" /><RightTime Value="\(seconds)" /></ScrollerTimePreserver>
        <TimeSelection><AnchorTime Value="0" /><OtherTime Value="0" /></TimeSelection><Legato Value="false" /><Ram Value="false" /><GrooveSettings><GrooveId Value="-1" /></GrooveSettings>
        <Disabled Value="false" /><VelocityAmount Value="0" />
        <FollowAction><FollowTime Value="4" /><IsLinked Value="true" /><LoopIterations Value="1" /><FollowActionA Value="4" /><FollowActionB Value="0" /><FollowChanceA Value="100" /><FollowChanceB Value="0" /><JumpIndexA Value="1" /><JumpIndexB Value="1" /><FollowActionEnabled Value="false" /></FollowAction>
        <Grid><FixedNumerator Value="1" /><FixedDenominator Value="16" /><GridIntervalPixel Value="20" /><Ntoles Value="2" /><SnapToGrid Value="true" /><Fixed Value="false" /></Grid>
        <FreezeStart Value="0" /><FreezeEnd Value="0" /><IsWarped Value="false" /><TakeId Value="\(take)" /><IsInKey Value="false" /><ScaleInformation><Root Value="0" /><Name Value="0" /></ScaleInformation>
        <AutomationEnvelopesListWrapper LomId="0" />
        <SampleRef><FileRef><RelativePathType Value="0" /><RelativePath Value="" /><Path Value="\(escape(url.path))" /><Type Value="1" /><LivePackName Value="" /><LivePackId Value="" /><OriginalFileSize Value="\(size)" /><OriginalCrc Value="0" /><SourceHint Value="" /></FileRef>
        <LastModDate Value="\(changed)" /><SourceContext /><SampleUsageHint Value="0" /><DefaultDuration Value="\(frames)" /><DefaultSampleRate Value="\(Int(rate))" /><SamplesToAutoWarp Value="0" /></SampleRef>
        <Onsets><UserOnsets /><HasUserOnsets Value="false" /></Onsets><WarpMode Value="0" /><GranularityTones Value="30" /><GranularityTexture Value="65" /><FluctuationTexture Value="25" /><TransientResolution Value="6" /><TransientLoopMode Value="2" /><TransientEnvelope Value="100" /><ComplexProFormants Value="100" /><ComplexProEnvelope Value="128" />
        <Sync Value="true" /><HiQ Value="true" /><Fade Value="true" />
        <Fades><FadeInLength Value="0" /><FadeOutLength Value="0" /><ClipFadesAreInitialized Value="true" /><CrossfadeInState Value="0" /><FadeInCurveSkew Value="0" /><FadeInCurveSlope Value="0" /><FadeOutCurveSkew Value="0" /><FadeOutCurveSlope Value="0" /><IsDefaultFadeIn Value="false" /><IsDefaultFadeOut Value="false" /></Fades>
        <PitchCoarse Value="0" /><PitchFine Value="0" /><SampleVolume Value="1" />
        <WarpMarkers><WarpMarker Id="0" SecTime="0" BeatTime="0" /><WarpMarker Id="1" SecTime="\(0.03125 * 60 / tempo)" BeatTime="0.03125" /></WarpMarkers>
        <SavedWarpMarkersForStretched /><MarkersGenerated Value="false" /><IsSongTempoLeader Value="false" /></AudioClip>
        """
    }

    /// A Live set is XML packed with gzip.
    private static func gzip(_ arguments: [String]) throws -> Data {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = arguments
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty else { throw Failure("The Live set couldn't be packed.") }
        return data
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
