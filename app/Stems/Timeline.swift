import AppKit
import Observation
import SwiftUI

/// Which stretch of the song the tracks show. Pinching and scrolling change it as they do in Logic.
@Observable final class Timeline {
    private(set) var duration: Double = 0.1
    /// The first second on screen, and how many are shown.
    private(set) var start: Double = 0
    private(set) var span: Double = 0.1
    /// Whether the view follows the playhead. Scrolling away from it stops that until playback starts again.
    @ObservationIgnored private var follows = true

    /// The closest view: a second across the tracks, or the whole song when it is shorter.
    private var closest: Double { min(1, duration) }
    var end: Double { start + span }
    var isZoomed: Bool { span < duration * 0.999 }
    var canZoomIn: Bool { span > closest * 1.001 }

    func reset(duration: Double) {
        self.duration = max(duration, 0.1)
        showAll()
        follows = true
    }

    func showAll() { start = 0; span = duration }

    func show(_ from: Double, _ to: Double) {
        span = min(duration, max(closest, to - from))
        start = min(max(0, (from + to - span) / 2), duration - span)
    }

    /// Zooms with the moment at `anchor` staying where it is on screen.
    func zoom(by factor: Double, anchor: Double, playhead: Double) {
        guard factor > 0, factor.isFinite else { return }
        let place = (anchor - start) / span
        let new = min(duration, max(closest, span / factor))
        start = min(max(0, anchor - place * new), duration - new)
        span = new
        follows = holds(playhead)
    }

    /// Zooms from the menu: around the playhead when it is on screen, as in Logic, or the middle of the view.
    func zoom(by factor: Double, playhead: Double) {
        zoom(by: factor, anchor: holds(playhead) ? playhead : start + span / 2, playhead: playhead)
    }

    func scroll(by seconds: Double, playhead: Double) {
        start = min(max(0, start + seconds), duration - span)
        follows = holds(playhead)
    }

    /// Brings the playhead into view, and follows it from here.
    func reveal(_ playhead: Double) { follows = true; follow(playhead) }

    /// Turns the page when the playhead runs off it.
    func follow(_ playhead: Double) {
        guard follows, isZoomed, !holds(playhead) else { return }
        start = min(max(0, playhead - span * 0.02), duration - span)
    }

    private func holds(_ time: Double) -> Bool { time >= start - 0.001 && time <= end + 0.001 }

    func x(_ time: Double, in width: CGFloat) -> CGFloat { (time - start) / span * width }
    func time(at x: CGFloat, in width: CGFloat) -> Double { min(duration, max(0, start + x / max(1, width) * span)) }
}

/// Laid over the tracks to learn where they are. Pinch to zoom around the pointer, swipe sideways to scroll, and with a
/// mouse, scroll with Option held to zoom or Shift to go sideways. Scrolling up and down is left to the list of tracks.
struct TimelineGestures: NSViewRepresentable {
    let timeline: Timeline
    let playhead: () -> Double

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.timeline = timeline; view.playhead = playhead }

    final class Catcher: NSView {
        var timeline: Timeline?
        var playhead: () -> Double = { 0 }
        private var monitor: Any?
        /// Whether the swipe under way goes sideways. Settled by its first movement, so a slanted one doesn't do both.
        private var sideways: Bool?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
                MainActor.assumeIsolated { self?.takes(event) ?? false } ? nil : event
            }
        }

        private func takes(_ event: NSEvent) -> Bool {
            guard let timeline, let window, event.window === window, window.attachedSheet == nil, bounds.width > 0 else { return false }
            let x = convert(event.locationInWindow, from: nil).x
            guard x >= 0, x <= bounds.width, window.contentLayoutRect.contains(event.locationInWindow) else { return false }
            let anchor = timeline.time(at: x, in: bounds.width)
            if event.type == .magnify {
                timeline.zoom(by: 1 + event.magnification, anchor: anchor, playhead: playhead())
                return true
            }
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            if event.modifierFlags.contains(.option) {
                timeline.zoom(by: exp(dy * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)), anchor: anchor, playhead: playhead())
                return true
            }
            if event.phase.isEmpty && event.momentumPhase.isEmpty { sideways = nil }       // a mouse wheel: each turn stands alone
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) { sideways = nil }
            if sideways == nil, dx != 0 || dy != 0 { sideways = abs(dx) > abs(dy) }
            guard sideways == true, dx != 0 else { return false }
            let points = event.hasPreciseScrollingDeltas ? dx : dx * 10
            timeline.scroll(by: -points / bounds.width * timeline.span, playhead: playhead())
            return true
        }
    }
}

/// Times along the top of the tracks, under a strip for the loop.
struct Ruler: View {
    let player: StemPlayer
    let timeline: Timeline
    @Binding var scrub: Double?
    /// The loop while it is being drawn or moved.
    @Binding var draft: Loop?

    private enum Grip { case start, end, whole, new }
    @State private var grip: Grip?
    @State private var hover: Grip?
    private static let strip: CGFloat = 16

    var body: some View {
        GeometryReader { box in
            let width = box.size.width
            VStack(spacing: 0) {
                loopStrip(width).frame(height: Self.strip)
                times.contentShape(.rect).gesture(Scrub(player: player, timeline: timeline, width: width, scrub: $scrub).gesture)
            }
        }
    }

    private func loopStrip(_ width: CGFloat) -> some View {
        let loop = draft ?? player.loop
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5).fill(.quinary)
            if let loop {
                let from = timeline.x(loop.start, in: width), to = timeline.x(loop.end, in: width)
                RoundedRectangle(cornerRadius: 5).fill(loop.isOn ? AnyShapeStyle(.yellow) : AnyShapeStyle(.gray.opacity(0.45)))
                    .overlay {
                        HStack {
                            Capsule().frame(width: 2, height: 8)
                            Spacer(minLength: 0)
                            Capsule().frame(width: 2, height: 8)
                        }
                        .foregroundStyle(loop.isOn ? .black.opacity(0.45) : .primary.opacity(0.35)).padding(.horizontal, 3)
                    }
                    .frame(width: max(4, to - from)).offset(x: from)
            }
        }
        .frame(width: width, alignment: .leading)
        .clipShape(.rect(cornerRadius: 5))
        .contentShape(.rect)
        .onContinuousHover { if case .active(let point) = $0 { hover = find(point.x, width) } else { hover = nil } }
        .pointerStyle(pointer)
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag($0, width) }.onEnded { drop($0, width) })
        .help("Drag to set a loop. Click the loop to turn it on or off.")
        .accessibilityElement()
        .accessibilityLabel("Loop")
        .accessibilityValue(loop.map { "\(AppModel.clock($0.start)) to \(AppModel.clock($0.end)), \($0.isOn ? "on" : "off")" } ?? "None")
        .accessibilityAction { player.toggleLoop(in: timeline.start...timeline.end) }
    }

    private var pointer: PointerStyle? {
        switch grip ?? hover {
        case .start, .end: .frameResize(position: .leading)
        case .whole: .grabIdle
        default: nil
        }
    }

    /// What is under the pointer. A loop too narrow for three parts still has its two ends.
    private func find(_ x: CGFloat, _ width: CGFloat) -> Grip {
        guard let loop = player.loop else { return .new }
        let from = timeline.x(loop.start, in: width), to = timeline.x(loop.end, in: width)
        let inside = min(6, (to - from) / 3)
        if x >= from - 5, x <= from + inside { return .start }
        if x >= to - inside, x <= to + 5 { return .end }
        return x > from && x < to ? .whole : .new
    }

    private func drag(_ value: DragGesture.Value, _ width: CGFloat) {
        let grip = self.grip ?? find(value.startLocation.x, width)
        self.grip = grip
        guard draft != nil || abs(value.translation.width) >= 3 else { return }
        let old = player.loop
        let moved = value.translation.width / width * timeline.span
        var from = 0.0, to = 0.0
        switch grip {
        case .new:
            let one = snap(value.startLocation.x, width), other = snap(value.location.x, width)
            from = min(one, other); to = max(one, other)
        case .start:
            to = old?.end ?? 0
            from = min(snap(value.location.x, width), to - Loop.shortest)
        case .end:
            from = old?.start ?? 0
            to = max(snap(value.location.x, width), from + Loop.shortest)
        case .whole:
            let length = (old?.end ?? 0) - (old?.start ?? 0)
            from = min(max(0, (old?.start ?? 0) + moved), timeline.duration - length)
            to = from + length
        }
        draft = Loop(start: max(0, from), end: min(timeline.duration, to), isOn: grip == .new ? true : old?.isOn ?? true)
    }

    private func drop(_ value: DragGesture.Value, _ width: CGFloat) {
        if let draft {
            if draft.end - draft.start >= Loop.shortest * 0.99 { player.setLoop(draft) }
        } else if grip != .new {
            player.toggleLoop(in: timeline.start...timeline.end)
        }
        draft = nil; grip = nil
    }

    /// The time under the pointer, or the playhead's when it is within a few points.
    private func snap(_ x: CGFloat, _ width: CGFloat) -> Double {
        abs(timeline.x(player.position, in: width) - x) < 6 ? player.position : timeline.time(at: x, in: width)
    }

    private var times: some View {
        let start = timeline.start, span = timeline.span, end = min(timeline.end, timeline.duration)
        return Canvas { context, size in
            guard size.width > 0 else { return }
            let step = [0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800].first { $0 / span * size.width >= 64 } ?? 3600
            for mark in Int((start / step).rounded(.down))...max(0, Int((end / step).rounded(.down))) {
                let time = Double(mark) * step, x = (time - start) / span * size.width
                let text = AppModel.clock(time.rounded(.down)) + (step < 1 ? String(format: ".%d", Int((time * 10).rounded()) % 10) : "")
                context.fill(Path(CGRect(x: x, y: size.height - 6, width: 1, height: 6)), with: .color(.secondary.opacity(0.6)))
                context.draw(Text(text).font(.caption).foregroundStyle(.secondary), at: CGPoint(x: x + 4, y: size.height - 11), anchor: .leading)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Click or drag to move the playhead, on the tracks and on the times above them.
struct Scrub {
    let player: StemPlayer
    let timeline: Timeline
    let width: CGFloat
    @Binding var scrub: Double?

    var gesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { scrub = timeline.time(at: $0.location.x, in: width) }
            .onEnded { _ in
                if let scrub { player.seek(to: scrub) }
                scrub = nil
            }
    }
}

/// The line showing where playback is, and the loop's two ends.
struct Playhead: View {
    let player: StemPlayer
    let timeline: Timeline
    @Binding var scrub: Double?
    let draft: Loop?

    var body: some View {
        GeometryReader { box in
            let width = box.size.width
            ZStack(alignment: .topLeading) {
                if let loop = draft ?? player.loop, loop.isOn {
                    Rectangle().fill(.yellow).frame(width: 1).offset(x: timeline.x(loop.start, in: width))
                    Rectangle().fill(.yellow).frame(width: 1).offset(x: timeline.x(loop.end, in: width) - 1)
                }
                Rectangle().fill(.primary).frame(width: 1).offset(x: timeline.x(scrub ?? player.position, in: width))
            }
            .frame(width: width, alignment: .leading).clipped()
            .allowsHitTesting(false)
            Color.clear.contentShape(Rectangle())
                .gesture(Scrub(player: player, timeline: timeline, width: width, scrub: $scrub).gesture)
        }
        .onChange(of: player.position) { if scrub == nil { timeline.follow(player.position) } }
        .onChange(of: player.isPlaying) { if player.isPlaying { timeline.reveal(player.position) } }
    }
}

/// Where the view is within the song, there only while zoomed in. Drag it to scroll.
struct TimelineScroller: View {
    let timeline: Timeline
    let player: StemPlayer
    @State private var from: Double?

    var body: some View {
        GeometryReader { box in
            let width = box.size.width, length = max(24, timeline.span / timeline.duration * width)
            let room = max(0.001, timeline.duration - timeline.span)
            Capsule().fill(.secondary.opacity(from == nil ? 0.5 : 0.8)).frame(width: length, height: 6)
                .frame(maxHeight: .infinity).contentShape(.rect)
                .offset(x: timeline.start / room * (width - length))
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { value in
                    let origin = from ?? timeline.start
                    from = origin
                    timeline.scroll(by: origin + value.translation.width / max(1, width - length) * room - timeline.start, playhead: player.position)
                }.onEnded { _ in from = nil })
        }
        .frame(height: 14)
        .opacity(timeline.isZoomed ? 1 : 0).allowsHitTesting(timeline.isZoomed)
        .accessibilityHidden(true)
    }
}
