import SwiftUI

/// The finished stems laid out as tracks: a waveform each, with mute, solo and a fader, and one playhead across them all.
struct MixerView: View {
    @Bindable var model: AppModel
    /// Where the playhead is being dragged to, until the mouse is let go.
    @State private var scrub: Double?
    /// The loop while it is being dragged.
    @State private var draft: Loop?
    /// The track last clicked, where a Shift-click starts from.
    @State private var anchor: String?

    private static let headerWidth: CGFloat = 280
    private static let colors: [Color] = [.blue, .green, .orange, .purple, .red, .teal, .yellow, .pink, .indigo, .mint, .cyan, .brown]

    var body: some View {
        let player = model.player, timeline = model.timeline
        let quiet = model.stems.filter(\.isQuiet)
        let shown = model.showsQuiet || quiet.count == model.stems.count ? model.stems : model.stems.filter { !$0.isQuiet }
        ScrollView {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(shown) { stem in 
                            TrackHeader(model: model, player: player, stem: stem, selected: model.selected.contains(stem.name))
                                .frame(height: model.trackHeight)
                                .onTapGesture { select(stem, in: shown) }
                                .accessibilityAction(named: "Select") { model.selected.formSymmetricDifference([stem.name]) }
                        }
                    }
                    .frame(width: Self.headerWidth)
                    VStack(spacing: 0) {
                        ForEach(shown) { stem in
                            WaveformLane(waveform: player.waveforms[stem.name], timeline: timeline, color: color(of: stem), audible: player.isAudible(stem.name))
                                .frame(height: model.trackHeight)
                        }
                    }
                    .overlay { Playhead(player: player, timeline: timeline, scrub: $scrub, draft: draft) }
                    .overlay { TimelineGestures(timeline: timeline) { player.position } }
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
            VStack(spacing: 0) {
                Messages(model: model)
                Ruler(player: player, timeline: timeline, scrub: $scrub, draft: $draft).frame(height: 42)
                    .padding(.leading, Self.headerWidth).padding(.trailing, 20).padding(.bottom, 4)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                TimelineScroller(timeline: timeline, player: player).padding(.leading, Self.headerWidth).padding(.trailing, 20)
                Transport(model: model, scrub: scrub).padding(.bottom, 16)
            }
        }
        .inspector(isPresented: $model.showsCleanup) {
            CleanupPanel(model: model).inspectorColumnWidth(min: 250, ideal: 280, max: 360)
        }
        .toolbar {
            if model.source != nil {
                ToolbarItem { Button("Split Again", systemImage: "arrow.trianglehead.2.clockwise") { model.again() }.help("Split Again") }
                ToolbarSpacer(.fixed)
            }
            ToolbarItemGroup {
                if model.current?.isFile != true {
                    Button("Save", systemImage: "square.and.arrow.down") { model.save() }.help("Save Project").disabled(model.isSaving)
                }
                Button("Show in Finder", systemImage: "folder") { model.showInFinder() }.help("Show in Finder")
                Menu("Export", systemImage: "square.and.arrow.up") {
                    Button("Bounce to WAV or MP3…") { model.bounce() }.disabled(model.isBouncing)
                    Button("Export Stems…") { model.exportStems() }
                    Button("Export to Logic…") { model.exportToLogic() }
                    Button("Export to Ableton Live…") { model.exportToAbleton() }
                }
                .menuIndicator(.hidden).help("Export")
            }
            ToolbarSpacer(.fixed)
            ToolbarItem { Button("Clean Up", systemImage: "wand.and.sparkles") { model.showsCleanup.toggle() }.help(model.showsCleanup ? "Hide Clean Up" : "Clean Up") }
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
    let model: AppModel
    let scrub: Double?

    var body: some View {
        let player = model.player, looping = player.loop?.isOn == true
        HStack(spacing: 16) {
            Button("Go to Beginning", systemImage: "backward.end.fill") { model.goToBeginning() }.help("Go to Beginning")
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                .font(.title2).frame(width: 24).help(player.isPlaying ? "Pause" : "Play")
            Button("Loop", systemImage: "repeat") { model.toggleLoop() }
                .foregroundStyle(looping ? AnyShapeStyle(.black) : AnyShapeStyle(.primary))
                .frame(width: 26, height: 26).background(looping ? AnyShapeStyle(.yellow) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
                .help(looping ? "Turn Loop Off (C)" : "Loop (C)").accessibilityAddTraits(looping ? .isSelected : [])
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
    let model: AppModel
    let player: StemPlayer
    let stem: Stem
    let selected: Bool

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(stem.title).lineLimit(1).foregroundStyle(player.isAudible(stem.name) ? .primary : .secondary)
                    if let cleanup = stem.cleanup {
                        Image(systemName: "sparkles").font(.caption).foregroundStyle(.secondary)
                            .help("Cleaned up: \(cleanup.summary)").accessibilityLabel("Cleaned up")
                    }
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onDrag { NSItemProvider(contentsOf: stem.heard) ?? NSItemProvider() }
                    .help("Drag to copy \(stem.url.lastPathComponent)")
                HStack(spacing: 6) {
                    Slider(value: Binding(get: { player.volume(stem.name) }, set: { player.setVolume($0, for: stem.name) }), in: 0...1)
                        .controlSize(.mini).help("Volume").accessibilityLabel("Volume of \(stem.title)")
                        .accessibilityValue(Decibels.text(player.volume(stem.name)))
                    LevelField(volume: Binding(get: { player.volume(stem.name) }, set: { player.setVolume($0, for: stem.name) }), title: stem.title)
                }
            }
            Toggle("M", isOn: Binding(get: { player.muted.contains(stem.name) }, set: { _ in player.toggleMute(stem.name) }))
                .toggleStyle(TrackSwitch(fill: .blue, letter: .white)).help("Mute").accessibilityLabel("Mute \(stem.title)")
            Toggle("S", isOn: Binding(get: { player.soloed.contains(stem.name) }, set: { _ in player.toggleSolo(stem.name) }))
                .toggleStyle(TrackSwitch(fill: .yellow, letter: .black)).help("Solo").accessibilityLabel("Solo \(stem.title)")
            midi
        }
        .padding(.leading, 20).padding(.trailing, 12)
        .frame(maxHeight: .infinity)
        .background { if selected { RoundedRectangle(cornerRadius: 8).fill(.tint.opacity(0.22)).padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 2) } }
        .contentShape(.rect)
        .accessibilityElement(children: .contain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension TrackHeader {
    /// Writes the track's notes as a MIDI file. While it does, it shows how far along it is, and a click stops it.
    @ViewBuilder fileprivate var midi: some View {
        let writing = model.writingMIDI, mine = writing?.stem == stem.name
        Button { if mine { model.cancelMIDI() } else { model.exportMIDI(stem) } } label: {
            Group {
                if mine, let done = writing?.progress {
                    if done > 0 { ProgressView(value: done).progressViewStyle(.circular) } else { ProgressView() }
                } else {
                    Image(systemName: "pianokeys").font(.callout)
                }
            }
            .controlSize(.small).foregroundStyle(.secondary)
            .frame(width: 26, height: 26).background(.quaternary, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(writing != nil && !mine)
        .help(mine ? "Stop Writing MIDI" : "Export to MIDI").accessibilityLabel(mine ? "Stop writing \(stem.title) as MIDI" : "Export \(stem.title) to MIDI")
    }
}

/// The fader's level in decibels. Double-click it to type one.
struct LevelField: View {
    @Binding var volume: Float
    let title: String
    @State private var typed: String?
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if typed != nil {
                TextField("Level", text: Binding(get: { typed ?? "" }, set: { typed = $0 }))
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing).focused($focused)
                    .onSubmit { finish() }.onExitCommand { typed = nil }
                    .onChange(of: focused) { if !focused { finish() } }
                    .task { try? await Task.sleep(for: .milliseconds(50)); focused = true }      // sooner, it isn't in the window yet
            } else {
                Text(Decibels.text(volume)).foregroundStyle(.secondary).lineLimit(1)
                    .contentShape(.rect)
                    .highPriorityGesture(TapGesture(count: 2).onEnded { typed = Decibels.text(volume).replacingOccurrences(of: " dB", with: "") })
                    .help("Double-click to type a level").accessibilityHidden(true)
            }
        }
        .font(.caption).monospacedDigit().frame(width: 50, alignment: .trailing)
    }

    private func finish() {
        if let typed, let level = Decibels.volume(typed) { volume = level }
        typed = nil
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

/// One stem drawn as a region, gray while it can't be heard. Its bars stay put in the song, so they slide as it scrolls.
struct WaveformLane: View {
    let waveform: Waveform?
    let timeline: Timeline
    let color: Color
    let audible: Bool

    var body: some View {
        let start = timeline.start, span = timeline.span, duration = timeline.duration
        Canvas { context, size in
            guard size.width > 0 else { return }
            let scale = size.width / span
            let region = CGRect(x: -start * scale, y: 0, width: duration * scale, height: size.height)
            context.fill(Path(roundedRect: region, cornerRadius: 8), with: .color(audible ? color.opacity(0.2) : .gray.opacity(0.1)))
            guard let waveform else { return }
            context.clip(to: Path(roundedRect: region, cornerRadius: 8))
            let seconds = 3 / scale, first = Int(start / seconds), count = Bars.count(in: min(size.width + 6, region.maxX))
            context.translateBy(x: CGFloat(first) * 3 - start * scale, y: 4)
            context.fill(Bars.path(count, in: CGSize(width: size.width, height: size.height - 8)) { bar in
                waveform.loudest(from: Double(first + bar) * seconds, to: Double(first + bar + 1) * seconds)
            }, with: .color(audible ? color : .gray.opacity(0.5)))
        }
        .padding(.vertical, 2)
    }
}
