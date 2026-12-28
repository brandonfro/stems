import Accelerate
import AVFoundation

nonisolated enum Waveform {
    /// The loudest sample in each of about `slices` equal stretches of the file, 0 to 1.
    static func peaks(of url: URL, slices: Int = 2000) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return [] }
        let per = max(1, Int(file.length) / slices)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(per * 64)) else { return [] }
        var peaks: [Float] = []
        peaks.reserveCapacity(slices + 1)
        while file.framePosition < file.length {
            guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            let frames = Int(buffer.frameLength)
            var start = 0
            while start < frames {
                let count = min(per, frames - start)
                var peak: Float = 0
                for channel in 0..<Int(buffer.format.channelCount) {
                    var loudest: Float = 0
                    vDSP_maxmgv(channels[channel] + start, 1, &loudest, vDSP_Length(count))
                    peak = max(peak, loudest)
                }
                peaks.append(min(1, peak))
                start += count
            }
        }
        return peaks
    }
}
