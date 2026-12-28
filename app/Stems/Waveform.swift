import Accelerate
import AVFoundation

/// A stem's outline for drawing: its loudest sample, 0 to 1, in each of 400 stretches a second, and the same again four
/// times coarser each time, so any zoom needs only a few values for a bar.
nonisolated struct Waveform: Sendable {
    private var perSecond = 1.0
    private var levels: [[Float]] = [[]]

    /// The loudest moment between two times, in seconds.
    func loudest(from: Double, to: Double) -> Float {
        var level = 0, rate = perSecond
        while level + 1 < levels.count, (to - from) * rate > 32 { level += 1; rate /= 4 }
        let values = levels[level]
        let first = max(0, Int(from * rate)), last = min(values.count, max(first + 1, Int(to * rate)))
        return first < last ? values[first..<last].max() ?? 0 : 0
    }

    init(of url: URL) {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return }
        let per = max(1, Int(file.processingFormat.sampleRate / 400))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(per * 1024)) else { return }
        var peaks: [Float] = []
        peaks.reserveCapacity(Int(file.length) / per + 1)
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
        perSecond = file.processingFormat.sampleRate / Double(per)
        levels = [peaks]
        while let last = levels.last, last.count > 256 {
            levels.append(stride(from: 0, to: last.count, by: 4).map { last[$0..<min($0 + 4, last.count)].max() ?? 0 })
        }
    }
}
