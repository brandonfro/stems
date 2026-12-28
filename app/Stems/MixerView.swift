import SwiftUI

/// The finished stems laid out as tracks: a waveform each, with mute, solo and a fader, and one playhead across them all.
struct MixerView: View {
    @Bindable var model: AppModel
    /// Where the playhead is being dragged to, until the mouse is let go.
    @State private var scrub: Double?

    private static let headerWidth: CGFloat = 290
    private static let rowHeight: CGFloat = 46
    private static let colors: [Color] = [.blue, .green, .orange, .purple, .red, .teal, .yellow, .pink, .indigo, .mint, .cyan, .brown]

    var body: some View {
        let player = model.player
        let quiet = model.stems.filter(\.isQuiet)
        let shown = model.showsQuiet || quiet.count == model.stems.count ? model.stems : model.stems.filter { !$0.isQuiet }
        VStack(alignment: .leading, spacing: 0) {
            SongHeader(model: model, closable: true)
            HStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button { player.toggle() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 18) }
                        .help(player.isPlaying ? "Pause" : "Play")
                    PlayClock(player: player, scrub: scrub)
                    Spacer()
                }
                .padding(.leading, 20)
                .frame(width: Self.headerWidth)
                Ruler(duration: player.duration)
            }
            .frame(height: 28)
            .padding(.trailing, 20).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            ForEach(shown) { stem in TrackHeader(player: player, stem: stem).frame(height: Self.rowHeight) }
                        }
                        .frame(width: Self.headerWidth)
                        VStack(spacing: 0) {
                            ForEach(shown) { stem in
                                WaveformLane(peaks: player.waveforms[stem.name] ?? [], color: color(of: stem), audible: player.isAudible(stem.name))
                                    .frame(height: Self.rowHeight)
                            }
                        }
                        .overlay { Playhead(player: player, scrub: $scrub) }
                    }
                    if !model.showsQuiet, !quiet.isEmpty, quiet.count < model.stems.count {
                        Button("Show \(quiet.count) quiet stem\(quiet.count == 1 ? "" : "s")") { model.showsQuiet = true }
                            .buttonStyle(.link).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10).padding(.leading, 20)
                            .help("Stems with almost nothing in them: " + quiet.map(\.title).joined(separator: ", "))
                    }
                }
                .padding(.trailing, 20)
            }
            HStack {
                Button("Show in Finder") { model.showInFinder() }
                Button("Export to Logic") { model.exportToLogic() }
                    .help("Makes a Logic session with each stem on its own track, at the level set here")
                Spacer()
                if model.source != nil { Button("Split Again") { model.again() } }
            }
            .controlSize(.large).padding(20)
        }
    }

    private func color(of stem: Stem) -> Color {
        Self.colors[(model.stems.firstIndex(of: stem) ?? 0) % Self.colors.count]
    }
}

/// A track's name and its controls. Drag the name out to copy the stem's file.
struct TrackHeader: View {
    let player: StemPlayer
    let stem: Stem

    var body: some View {
        HStack(spacing: 6) {
            Text(stem.title).lineLimit(1)
                .foregroundStyle(player.isAudible(stem.name) ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onDrag { NSItemProvider(contentsOf: stem.url) ?? NSItemProvider() }
                .help("Drag to copy \(stem.url.lastPathComponent)")
            Toggle("M", isOn: Binding(get: { player.muted.contains(stem.name) }, set: { _ in player.toggleMute(stem.name) }))
                .tint(.blue).help("Mute").accessibilityLabel("Mute \(stem.title)")
            Toggle("S", isOn: Binding(get: { player.soloed.contains(stem.name) }, set: { _ in player.toggleSolo(stem.name) }))
                .tint(.yellow).help("Solo").accessibilityLabel("Solo \(stem.title)")
            Slider(value: Binding(get: { player.volume(stem.name) }, set: { player.setVolume($0, for: stem.name) }), in: 0...1)
                .frame(width: 80).help("Volume").accessibilityLabel("Volume of \(stem.title)")
        }
        .toggleStyle(.button).controlSize(.small)
        .padding(.leading, 20).padding(.trailing, 12)
    }
}

/// One stem drawn as a region, dimmed while it can't be heard.
struct WaveformLane: View {
    let peaks: [Float]
    let color: Color
    let audible: Bool

    var body: some View {
        Canvas { context, size in
            let columns = Int(size.width)
            guard peaks.count > 1, columns > 1 else { return }
            let middle = size.height / 2
            var path = Path()
            for x in 0..<columns {
                let from = x * peaks.count / columns
                let to = min(peaks.count, max(from + 1, (x + 1) * peaks.count / columns))
                let peak = peaks[from..<to].max() ?? 0
                let reach = max(0.5, CGFloat(peak.squareRoot()) * (middle - 3))      // square root, so quiet passages still show
                path.addRect(CGRect(x: CGFloat(x), y: middle - reach, width: 1, height: reach * 2))
            }
            context.fill(path, with: .color(color))
        }
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
        .opacity(audible ? 1 : 0.3)
        .padding(.vertical, 2)
    }
}

/// The line showing where playback is. Click or drag anywhere on the tracks to move it.
struct Playhead: View {
    let player: StemPlayer
    @Binding var scrub: Double?

    var body: some View {
        GeometryReader { box in
            let length = max(player.duration, 0.1)
            Rectangle().fill(.primary).frame(width: 1)
                .offset(x: box.size.width * (scrub ?? player.position) / length)
                .allowsHitTesting(false)
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { scrub = min(length, max(0, $0.location.x / box.size.width * length)) }
                    .onEnded { _ in
                        if let scrub { player.seek(to: scrub) }
                        scrub = nil
                    })
        }
    }
}

struct PlayClock: View {
    let player: StemPlayer
    let scrub: Double?

    var body: some View {
        Text(AppModel.clock(scrub ?? player.position)).monospacedDigit()
    }
}

/// Times along the top of the tracks.
struct Ruler: View {
    let duration: Double

    var body: some View {
        Canvas { context, size in
            guard duration > 0, size.width > 0 else { return }
            let step = [1.0, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800].first { $0 / duration * size.width >= 64 } ?? 3600
            var time = 0.0
            while time < duration {
                let x = time / duration * size.width
                context.fill(Path(CGRect(x: x, y: size.height - 6, width: 1, height: 6)), with: .color(.secondary.opacity(0.6)))
                context.draw(Text(AppModel.clock(time)).font(.caption).foregroundStyle(.secondary),
                             at: CGPoint(x: x + 4, y: size.height - 12), anchor: .leading)
                time += step
            }
        }
        .accessibilityHidden(true)
    }
}
