import SwiftUI

/// The finished stems laid out as tracks: a waveform each, with mute, solo and a fader, and one playhead across them all.
struct MixerView: View {
    @Bindable var model: AppModel
    /// Where the playhead is being dragged to, until the mouse is let go.
    @State private var scrub: Double?
    /// The track last clicked, where a Shift-click starts from.
    @State private var anchor: String?

    private static let headerWidth: CGFloat = 220
    private static let rowHeight: CGFloat = 54
    private static let colors: [Color] = [.blue, .green, .orange, .purple, .red, .teal, .yellow, .pink, .indigo, .mint, .cyan, .brown]

    var body: some View {
        let player = model.player
        let quiet = model.stems.filter(\.isQuiet)
        let shown = model.showsQuiet || quiet.count == model.stems.count ? model.stems : model.stems.filter { !$0.isQuiet }
        ScrollView {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(shown) { stem in 
                            TrackHeader(player: player, stem: stem, selected: model.selected.contains(stem.name))
                                .frame(height: Self.rowHeight)
                                .onTapGesture { select(stem, in: shown) }
                                .accessibilityAction(named: "Select") { model.selected.formSymmetricDifference([stem.name]) }
                        }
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
            .padding(.trailing, 20).padding(.top, 4)
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            Ruler(duration: player.duration).frame(height: 26)
                .padding(.leading, Self.headerWidth).padding(.trailing, 20).padding(.bottom, 4)
        }
        .safeAreaInset(edge: .bottom) { Transport(player: player, scrub: scrub).padding(.bottom, 16) }
        .toolbar {
            if model.source != nil {
                ToolbarItem { Button("Split Again", systemImage: "arrow.trianglehead.2.clockwise") { model.again() }.help("Split Again") }
                ToolbarSpacer(.fixed)
            }
            ToolbarItemGroup {
                Button("Show in Finder", systemImage: "folder") { model.showInFinder() }.help("Show in Finder")
                Menu("Export", systemImage: "square.and.arrow.up") {
                    Button("Bounce to WAV or MP3…") { model.bounce() }.disabled(model.isBouncing)
                    Button("Export Stems…") { model.exportStems() }
                    Button("Export to Logic…") { model.exportToLogic() }
                }
                .menuIndicator(.hidden).help("Export")
            }
        }
    }

    /// As in Logic: a click selects one track, Command adds or removes one, Shift takes every track up to it.
    private func select(_ stem: Stem, in shown: [Stem]) {
        let keys = NSEvent.modifierFlags
        if keys.contains(.shift), let from = shown.firstIndex(where: { $0.name == anchor }), let to = shown.firstIndex(of: stem) {
            model.selected = Set(shown[min(from, to)...max(from, to)].map(\.name))
            return
        }
        if keys.contains(.command) { model.selected.formSymmetricDifference([stem.name]) }
        else { model.selected = model.selected == [stem.name] ? [] : [stem.name] }
        anchor = stem.name
    }

    private func color(of stem: Stem) -> Color {
        Self.colors[(model.stems.firstIndex(of: stem) ?? 0) % Self.colors.count]
    }
}

/// Playback, floating over the tracks.
struct Transport: View {
    let player: StemPlayer
    let scrub: Double?

    var body: some View {
        HStack(spacing: 16) {
            Button("Go to Beginning", systemImage: "backward.end.fill") { player.seek(to: 0) }.help("Go to Beginning")
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                .font(.title2).frame(width: 24).help(player.isPlaying ? "Pause" : "Play")
            HStack(spacing: 4) {
                Text(AppModel.clock(scrub ?? player.position))
                Text("/ " + AppModel.clock(player.duration)).foregroundStyle(.secondary)
            }
            .monospacedDigit()
        }
        .labelStyle(.iconOnly).buttonStyle(.plain)
        .padding(.horizontal, 20).frame(height: 44)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// A track's name and its controls. Click to select it, or drag the name out to copy the stem's file.
struct TrackHeader: View {
    let player: StemPlayer
    let stem: Stem
    let selected: Bool

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(stem.title).lineLimit(1)
                    .foregroundStyle(player.isAudible(stem.name) ? .primary : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onDrag { NSItemProvider(contentsOf: stem.url) ?? NSItemProvider() }
                    .help("Drag to copy \(stem.url.lastPathComponent)")
                Slider(value: Binding(get: { player.volume(stem.name) }, set: { player.setVolume($0, for: stem.name) }), in: 0...1)
                    .controlSize(.mini).help("Volume").accessibilityLabel("Volume of \(stem.title)")
            }
            Toggle("M", isOn: Binding(get: { player.muted.contains(stem.name) }, set: { _ in player.toggleMute(stem.name) }))
                .toggleStyle(TrackSwitch(fill: .blue, letter: .white)).help("Mute").accessibilityLabel("Mute \(stem.title)")
            Toggle("S", isOn: Binding(get: { player.soloed.contains(stem.name) }, set: { _ in player.toggleSolo(stem.name) }))
                .toggleStyle(TrackSwitch(fill: .yellow, letter: .black)).help("Solo").accessibilityLabel("Solo \(stem.title)")
        }
        .padding(.leading, 20).padding(.trailing, 12)
        .frame(maxHeight: .infinity)
        .background { if selected { RoundedRectangle(cornerRadius: 8).fill(.tint.opacity(0.22)).padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 2) } }
        .contentShape(.rect)
        .accessibilityElement(children: .contain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Mute or solo: a solid block of color when on, so it reads at a glance and in a window that isn't in front.
struct TrackSwitch: ToggleStyle {
    let fill: Color
    let letter: Color

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label.font(.callout.weight(.bold))
                .foregroundStyle(configuration.isOn ? AnyShapeStyle(letter) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .background(configuration.isOn ? AnyShapeStyle(fill) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// A waveform as rounded bars, 2 points wide and 1 apart.
nonisolated enum Bars {
    static func count(in width: CGFloat) -> Int { max(0, Int((width + 1) / 3)) }

    /// `value` gives each bar's loudness, 0 to 1.
    static func path(_ count: Int, in size: CGSize, value: (Int) -> Float) -> Path {
        var path = Path()
        for bar in 0..<count {
            let height = max(2, CGFloat(value(bar).squareRoot()) * size.height)      // square root, so quiet passages still show
            path.addRoundedRect(in: CGRect(x: CGFloat(bar) * 3, y: (size.height - height) / 2, width: 2, height: height), cornerSize: CGSize(width: 1, height: 1))
        }
        return path
    }
}

/// One stem drawn as a region, gray while it can't be heard.
struct WaveformLane: View {
    let peaks: [Float]
    let color: Color
    let audible: Bool

    var body: some View {
        Canvas { context, size in
            let columns = Bars.count(in: size.width)
            guard peaks.count > 1, columns > 1 else { return }
            context.fill(Bars.path(columns, in: size) { column in
                let from = column * peaks.count / columns
                let to = min(peaks.count, max(from + 1, (column + 1) * peaks.count / columns))
                return peaks[from..<to].max() ?? 0
            }, with: .color(audible ? color : .gray.opacity(0.5)))
        }
        .padding(.vertical, 4)
        .background(audible ? color.opacity(0.2) : .gray.opacity(0.1), in: .rect(cornerRadius: 8))
        .clipShape(.rect(cornerRadius: 8))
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
