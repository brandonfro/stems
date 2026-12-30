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
    /// The stretch that repeats while it is on.
    private(set) var loop: Loop?
    /// Each stem's outline for drawing. Filled in after loading.
    private(set) var waveforms: [String: Waveform] = [:]

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var tracks: [(name: String, node: AVAudioPlayerNode, file: AVAudioFile)] = []
    @ObservationIgnored private var startedAt: Double = 0     // song position when playback last started
    @ObservationIgnored private var clock: Timer?
    /// The loop being played, when there is one, and how many times round have been handed to the audio engine.
    @ObservationIgnored private var round: (loop: Loop, queued: Int)?
    /// Called whenever a fader, mute, solo or the loop is changed by hand.
    @ObservationIgnored var mixChanged: (() -> Void)?
    @ObservationIgnored private var drawing: Task<Void, Never>?
    /// Tracks kept silent whatever the mix says, while listening to what cleaning took out of the others.
    private(set) var hushed: Set<String> = []

    func load(_ stems: [Stem], mix: Mix = Mix(), loop: Loop? = nil, draws: Bool = true) {
        stop()
        tracks.forEach { engine.detach($0.node) }
        tracks = stems.compactMap { stem in
            guard let file = try? AVAudioFile(forReading: stem.heard) else { return nil }
            let node = AVAudioPlayerNode()
            engine.attach(node)
            guard (try? engine.connectNode(node, to: engine.mainMixerNode, format: file.processingFormat)) != nil else { engine.detach(node); return nil }
            return (stem.name, node, file)
        }
        duration = tracks.map { Double($0.file.length) / $0.file.processingFormat.sampleRate }.max() ?? 0
        position = 0; waveforms = [:]; hushed = []
        self.mix = mix
        self.loop = loop.flatMap { $0.end <= duration + 0.01 && $0.end - $0.start >= Loop.shortest * 0.9 ? $0 : nil }
        applyVolumes()
        drawing?.cancel()
        if draws { draw() }
    }

    /// Outlines the tracks that have none yet.
    private func draw() {
        drawing?.cancel()
        let files = tracks.filter { waveforms[$0.name] == nil }.map { ($0.name, $0.file.url) }
        drawing = Task { [weak self] in
            for (name, url) in files {
                let peaks = await Task.detached(priority: .userInitiated) { Waveform(of: url) }.value
                guard !Task.isCancelled else { return }
                self?.waveforms[name] = peaks
            }
        }
    }

    /// Puts other files on some of the tracks and carries on from the same place, with the same mix.
    func swap(_ files: [String: URL], hushing: Set<String> = []) {
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        for index in tracks.indices {
            guard let url = files[tracks[index].name], let file = try? AVAudioFile(forReading: url) else { continue }
            tracks[index].file = file
            waveforms[tracks[index].name] = nil
        }
        hushed = hushing
        applyVolumes()
        draw()
        if wasPlaying { play() }
    }

    /// Starts from the loop when it is on and the playhead is outside it, as in Logic.
    func toggle() {
        if isPlaying { pause(); return }
        if let loop, loop.isOn, position < loop.start || position >= loop.end - 0.01 { position = loop.start }
        play()
    }

    /// Return: back to the start of the loop when it is on, and from there to the start of the song.
    func goToBeginning() {
        if let loop, loop.isOn, position > loop.start + 0.01 { seek(to: loop.start) } else { seek(to: 0) }
    }

    /// Plays on from the playhead. Before or inside a loop that is on, it goes round; past it, on to the end.
    func play() {
        guard !tracks.isEmpty else { return }
        if position >= duration - 0.05 { position = 0 }
        try? engine.start()
        // Every stem starts from the same frame at the same moment a little ahead, so they stay sample-aligned.
        let begin = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.08))
        startedAt = position
        round = loop.flatMap { $0.isOn && position < $0.end - 0.01 ? ($0, 0) : nil }
        tracks.forEach { $0.node.stop() }
        if round != nil { queueRounds(played: 0) }
        for track in tracks {
            let rate = track.file.processingFormat.sampleRate
            let frame = AVAudioFramePosition(position * rate)
            if round == nil {
                guard frame < track.file.length else { continue }
                track.node.scheduleSegment(track.file, startingFrame: frame, frameCount: AVAudioFrameCount(track.file.length - frame), at: nil)
            }
            try? track.node.playAudio(at: begin)
        }
        isPlaying = true
        clock?.invalidate()
        let clock = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(clock, forMode: .common)      // so it runs on while a menu is open or a fader is held
        self.clock = clock
    }

    /// Hands the audio engine the next times round the loop, ten seconds ahead. Each starts on the exact sample where the
    /// last one ends, so there is no gap.
    private func queueRounds(played: Double) {
        guard var round else { return }
        let first = round.loop.end - startedAt, length = round.loop.end - round.loop.start
        while round.queued < 2 || first + Double(round.queued - 1) * length < played + 10 {
            for track in tracks {
                let rate = track.file.processingFormat.sampleRate
                func frame(_ time: Double) -> AVAudioFramePosition { AVAudioFramePosition((time * rate).rounded()) }
                let end = frame(round.loop.end), from = round.queued == 0 ? frame(startedAt) : frame(round.loop.start)
                let when = round.queued == 0 ? 0 : end - frame(startedAt) + AVAudioFramePosition(round.queued - 1) * (end - frame(round.loop.start))
                let count = min(end, track.file.length) - from
                guard count > 0 else { continue }
                track.node.scheduleSegment(track.file, startingFrame: from, frameCount: AVAudioFrameCount(count),
                                           at: AVAudioTime(sampleTime: when, atRate: rate))
            }
            round.queued += 1
        }
        self.round = round
    }

    /// Sets the loop, or takes it away. While playing, playback carries on from where it is.
    func setLoop(_ new: Loop?) {
        guard new != loop else { return }
        let matters = new?.isOn == true || loop?.isOn == true
        loop = new
        if isPlaying, matters { pause(); play() }
        mixChanged?()
    }

    /// Turns the loop on or off. With none set yet, it is the stretch on screen.
    func toggleLoop(in view: ClosedRange<Double>) {
        guard !tracks.isEmpty else { return }
        var new = loop ?? Loop(start: view.lowerBound, end: min(view.upperBound, duration), isOn: false)
        guard new.end - new.start >= Loop.shortest * 0.9 else { return }
        new.isOn.toggle()
        setLoop(new)
    }

    /// Puts one end of the loop at the playhead. An end that would come before the other takes it along.
    func setLoopStart() {
        let start = min(position, duration - Loop.shortest)
        guard start >= 0 else { return }
        let end = loop.map(\.end) ?? duration
        setLoop(Loop(start: start, end: end >= start + Loop.shortest ? end : duration, isOn: true))
    }

    func setLoopEnd() {
        let end = max(position, Loop.shortest)
        guard end <= duration else { return }
        let start = loop.map(\.start) ?? 0
        setLoop(Loop(start: start <= end - Loop.shortest ? start : 0, end: end, isOn: true))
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

    func isAudible(_ name: String) -> Bool { mix.isAudible(name) && !hushed.contains(name) }

    /// Takes over a mix changed elsewhere.
    func setMix(_ new: Mix) { mix = new; applyVolumes() }

    func toggleMute(_ name: String) {
        if mix.muted.contains(name) { mix.muted.remove(name) } else { mix.muted.insert(name) }
        applyVolumes(); mixChanged?()
    }

    func toggleSolo(_ name: String) {
        if mix.soloed.contains(name) { mix.soloed.remove(name) } else { mix.soloed.insert(name) }
        applyVolumes(); mixChanged?()
    }

    func volume(_ name: String) -> Float { mix.volume(name) }

    func setVolume(_ volume: Float, for name: String) {
        mix.volumes[name] = min(1, max(0, volume))
        applyVolumes(); mixChanged?()
    }

    private func applyVolumes() { tracks.forEach { $0.node.volume = isAudible($0.name) ? volume($0.name) : 0 } }

    /// Runs while playing: follows the audio, and stops at the end of the song.
    private func tick() {
        readPosition()
        if isPlaying, round == nil, position >= duration - 0.02 { pause(); position = duration }
    }

    /// Reads how far the audio has actually played. Never stops playback itself, so `pause` can call it.
    private func readPosition() {
        guard isPlaying, let track = tracks.first, let render = track.node.lastRenderTime,
              let played = track.node.playerTime(forNodeTime: render) else { return }
        let time = max(0, Double(played.sampleTime) / played.sampleRate)
        guard let loop = round?.loop else { position = min(duration, startedAt + time); return }
        let past = time - (loop.end - startedAt)
        position = past < 0 ? startedAt + time : loop.start + past.truncatingRemainder(dividingBy: loop.end - loop.start)
        queueRounds(played: time)
    }
}
