import AVFoundation
import Observation

/// Plays the stems together, in time, so any of them can be switched off or heard alone.
@Observable final class StemPlayer {
    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    var position: Double = 0
    private(set) var mix = Mix()
    var muted: Set<String> { mix.muted }
    var soloed: Set<String> { mix.soloed }
    /// Each stem's outline for drawing: its loudest sample in each of a fixed number of slices. Filled in after loading.
    private(set) var waveforms: [String: [Float]] = [:]

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var tracks: [(name: String, node: AVAudioPlayerNode, file: AVAudioFile)] = []
    @ObservationIgnored private var startedAt: Double = 0     // song position when playback last started
    @ObservationIgnored private var clock: Timer?
    /// Called whenever a fader, mute or solo is changed by hand.
    @ObservationIgnored var mixChanged: (() -> Void)?
    @ObservationIgnored private var drawing: Task<Void, Never>?

    func load(_ stems: [Stem], mix: Mix = Mix()) {
        stop()
        tracks.forEach { engine.detach($0.node) }
        tracks = stems.compactMap { stem in
            guard let file = try? AVAudioFile(forReading: stem.url) else { return nil }
            let node = AVAudioPlayerNode()
            engine.attach(node)
            guard (try? engine.connectNode(node, to: engine.mainMixerNode, format: file.processingFormat)) != nil else { engine.detach(node); return nil }
            return (stem.name, node, file)
        }
        duration = tracks.map { Double($0.file.length) / $0.file.processingFormat.sampleRate }.max() ?? 0
        position = 0; waveforms = [:]
        self.mix = mix
        applyVolumes()
        drawing?.cancel()
        drawing = Task { [weak self] in
            for stem in stems {
                let peaks = await Task.detached(priority: .userInitiated) { Waveform.peaks(of: stem.url) }.value
                guard !Task.isCancelled else { return }
                self?.waveforms[stem.name] = peaks
            }
        }
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard !tracks.isEmpty else { return }
        if position >= duration - 0.05 { position = 0 }
        try? engine.start()
        // Every stem starts from the same frame at the same moment a little ahead, so they stay sample-aligned.
        let begin = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.08))
        for track in tracks {
            let rate = track.file.processingFormat.sampleRate
            let frame = AVAudioFramePosition(position * rate)
            guard frame < track.file.length else { continue }
            track.node.stop()
            track.node.scheduleSegment(track.file, startingFrame: frame, frameCount: AVAudioFrameCount(track.file.length - frame), at: nil)
            try? track.node.playAudio(at: begin)
        }
        startedAt = position
        isPlaying = true
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func pause() {
        readPosition()
        tracks.forEach { $0.node.stop() }
        clock?.invalidate(); clock = nil
        isPlaying = false
    }

    func stop() { pause(); engine.stop(); position = 0 }

    func seek(to seconds: Double) {
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        position = min(max(0, seconds), duration)
        if wasPlaying { play() }
    }

    /// Mute and solo work as they do in Logic: any soloed stem silences the rest, and a muted stem stays silent.
    func isAudible(_ name: String) -> Bool { !muted.contains(name) && (soloed.isEmpty || soloed.contains(name)) }

    func toggleMute(_ name: String) {
        if mix.muted.contains(name) { mix.muted.remove(name) } else { mix.muted.insert(name) }
        applyVolumes(); mixChanged?()
    }

    func toggleSolo(_ name: String) {
        if mix.soloed.contains(name) { mix.soloed.remove(name) } else { mix.soloed.insert(name) }
        applyVolumes(); mixChanged?()
    }

    func volume(_ name: String) -> Float { mix.volumes[name] ?? 1 }

    func setVolume(_ volume: Float, for name: String) {
        mix.volumes[name] = min(1, max(0, volume))
        applyVolumes(); mixChanged?()
    }

    private func applyVolumes() { tracks.forEach { $0.node.volume = isAudible($0.name) ? volume($0.name) : 0 } }

    /// Runs while playing: follows the audio, and stops at the end of the song.
    private func tick() {
        readPosition()
        if isPlaying, position >= duration - 0.02 { pause(); position = duration }
    }

    /// Reads how far the audio has actually played. Never stops playback itself, so `pause` can call it.
    private func readPosition() {
        guard isPlaying, let track = tracks.first, let render = track.node.lastRenderTime,
              let played = track.node.playerTime(forNodeTime: render) else { return }
        position = min(duration, startedAt + max(0, Double(played.sampleTime) / played.sampleRate))
    }
}
