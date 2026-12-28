import AVFoundation

/// A session Logic can open: Final Cut Pro XML, which Logic imports as one audio track per clip lane.
nonisolated enum LogicSession {
    /// Every track starts at zero on its own lane, at its fader level. The audio stays where it is and is referred to by path.
    static func xml(name: String, tracks: [(title: String, url: URL, volume: Float)]) throws -> String {
        struct Clip { let title: String, url: URL, time: String, decibels: Double? }
        var clips: [Clip] = []
        var longest = (frames: AVAudioFramePosition(0), rate: 44100.0)
        var channels = 2
        for track in tracks {
            let file = try AVAudioFile(forReading: track.url)
            let rate = file.fileFormat.sampleRate
            if Double(file.length) / rate > Double(longest.frames) / longest.rate { longest = (file.length, rate) }
            channels = Int(file.fileFormat.channelCount)
            clips.append(Clip(title: track.title, url: track.url, time: "\(file.length)/\(Int(rate))s",
                              decibels: track.volume >= 0.999 ? nil : max(-96, 20 * log10(Double(max(track.volume, 0.00001))))))
        }
        let length = "\(longest.frames)/\(Int(longest.rate))s"
        let rates = [32000: "32k", 44100: "44.1k", 48000: "48k", 88200: "88.2k", 96000: "96k", 176400: "176.4k", 192000: "192k"]
        let project = escape(name)

        var lines = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            "<!DOCTYPE fcpxml>",
            #"<fcpxml version="1.8">"#,
            "    <resources>",
            #"        <format id="r1" name="FFVideoFormat1080p30" frameDuration="100/3000s" width="1920" height="1080"/>"#,
        ]
        for (index, clip) in clips.enumerated() {
            lines.append(#"        <asset id="r\#(index + 2)" name="\#(escape(clip.title))" src="\#(escape(clip.url.absoluteString))" start="0s" duration="\#(clip.time)" hasAudio="1" audioSources="1" audioChannels="\#(channels)" audioRate="\#(Int(longest.rate))"/>"#)
        }
        lines += [
            "    </resources>",
            "    <library>",
            #"        <event name="\#(project)">"#,
            #"            <project name="\#(project)">"#,
            #"                <sequence format="r1" duration="\#(length)" tcStart="0s" tcFormat="NDF" audioLayout="\#(channels == 1 ? "mono" : "stereo")" audioRate="\#(rates[Int(longest.rate)] ?? "48k")">"#,
            "                    <spine>",
            #"                        <gap name="Gap" offset="0s" start="0s" duration="\#(length)">"#,
        ]
        for (index, clip) in clips.enumerated() {
            let open = #"                            <asset-clip name="\#(escape(clip.title))" ref="r\#(index + 2)" lane="\#(-(index + 1))" offset="0s" start="0s" duration="\#(clip.time)" audioRole="music""#
            if let decibels = clip.decibels {
                lines.append(open + ">")
                lines.append(#"                                <adjust-volume amount="\#(String(format: "%.1f", decibels))dB"/>"#)
                lines.append("                            </asset-clip>")
            } else {
                lines.append(open + "/>")
            }
        }
        lines += ["                        </gap>", "                    </spine>", "                </sequence>", "            </project>",
                  "        </event>", "    </library>", "</fcpxml>", ""]
        return lines.joined(separator: "\n")
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
