import SwiftUI

/// The card a song is split from: first how to split it, then, in the same place, how far along it is.
struct SplitCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 22) { content }
            .padding(24)
            .frame(maxWidth: 460)
            .background(.quinary, in: .rect(cornerRadius: 30))
            .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(.separator.opacity(0.6)) }
    }
}

/// Which model, and how much its windows overlap: more is smoother and slower.
struct SplitSettings: View {
    @Bindable var model: AppModel

    var body: some View {
        if let option = model.option {
            VStack(spacing: 22) {
                SplitCard {
                    ZStack(alignment: .top) {
                        HStack {
                            corner("Quickest", "bolt", on: model.overlap == Overlap.least) { model.overlap = Overlap.least }
                            Spacer()
                            corner("Reset", "arrow.counterclockwise", on: false) { model.overlap = option.overlap }
                                .disabled(model.overlap == option.overlap)
                        }
                        VStack(spacing: 4) {
                            Text(Overlap.name(model.overlap)).font(.title2.weight(.medium)).foregroundStyle(.tint)
                                .contentTransition(.opacity)
                            Menu {
                                Picker("Model", selection: $model.choice) {
                                    ForEach(model.options) { Text("\($0.name) (\($0.modelName))").tag($0.id) }
                                }
                                .pickerStyle(.inline).labelsHidden()
                            } label: {
                                HStack(spacing: 5) {
                                    Text(option.name)
                                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                                }
                                .font(.title3).foregroundStyle(.secondary).contentShape(.rect)
                            }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            .help("Choose how many stems").accessibilityLabel("Stems, \(option.name)")
                        }
                    }
                    HStack(spacing: 14) {
                        OverlapSlider(overlap: $model.overlap)
                        MaximumButton(isOn: model.overlap == Overlap.maximum) { model.toggleMaximum() }
                    }
                    Toggle("Normalize", isOn: $model.normalizes).toggleStyle(.checkbox)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help("Brings the song's loudest moment to just under full level before splitting, so a quiet song gives louder stems")
                    Toggle("Clean up afterwards", isOn: $model.cleansUp).toggleStyle(.checkbox)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help("Takes watery and ringing leftovers out of the stems once they are split. The originals are kept")
                }
                VStack(spacing: 6) {
                    Text(AppModel.about(model.estimate(option)).capitalizedFirst).font(.title3).monospacedDigit()
                    Text("\(Overlap.percent(model.overlap)) overlap. \(Overlap.passes(model.overlap))").foregroundStyle(.secondary)
                    Text(option.stems.map { Stem(name: $0, url: URL(filePath: "/")).title }.joined(separator: ", "))
                        .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
                }
                .multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
    }

    private func corner(_ title: String, _ symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: on ? symbol + ".fill" : symbol, action: action)
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
            .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .frame(width: 32, height: 32).contentShape(.rect)
            .help(title).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// How much each window overlaps the next, and what to call it.
nonisolated enum Overlap {
    static let least = 0.1, most = 0.8, maximum = 0.9
    /// The slider's stops, a dot for each.
    static let stops = stride(from: 10, through: 80, by: 5).map { Double($0) / 100 }

    static func name(_ overlap: Double) -> String {
        switch overlap {
        case ..<0.24: "Quick"
        case ..<0.49: "Balanced"
        case ..<0.69: "Smooth"
        case ..<0.85: "Smoothest"
        default: "Maximum"
        }
    }

    static func percent(_ overlap: Double) -> String { "\(Int((overlap * 100).rounded()))%" }

    static func passes(_ overlap: Double) -> String {
        let times = Int((1 / (1 - overlap)).rounded())
        return times < 2 ? "Each moment is split once, with a blend at the joins."
            : "Each moment is split about \(times == 2 ? "twice" : "\(times) times") and blended."
    }

    /// The stop one along, for the keyboard and the menu.
    static func step(_ overlap: Double, by steps: Int) -> Double {
        let at = stops.firstIndex { abs($0 - overlap) < 0.001 } ?? stops.count
        return stops[min(max(at + steps, 0), stops.count - 1)]
    }
}

/// A thick track with a dot at every stop. Click or drag anywhere on it, or use the arrow keys.
struct OverlapSlider: View {
    @Binding var overlap: Double
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private static let height: CGFloat = 46, knob: CGFloat = 52

    var body: some View {
        let stops = Overlap.stops
        let place = CGFloat(stops.firstIndex { abs($0 - overlap) < 0.001 } ?? stops.count - 1) / CGFloat(stops.count - 1)
        GeometryReader { space in
            let travel = space.size.width - Self.knob, middle = space.size.height / 2
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: Self.height)
                Capsule().fill(.tint).frame(width: Self.knob + travel * place, height: Self.height)
                ForEach(stops.indices, id: \.self) { index in
                    let at = CGFloat(index) / CGFloat(stops.count - 1)
                    Circle().fill(at < place ? AnyShapeStyle(.white.opacity(0.6)) : AnyShapeStyle(.secondary))
                        .frame(width: 5, height: 5).position(x: Self.knob / 2 + travel * at, y: middle)
                }
                Circle().fill(.white).shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                    .frame(width: Self.knob, height: Self.knob).position(x: Self.knob / 2 + travel * place, y: middle)
            }
            .contentShape(.capsule)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let at = min(max((drag.location.x - Self.knob / 2) / max(travel, 1), 0), 1)
                set(stops[Int((at * CGFloat(stops.count - 1)).rounded())])
            })
        }
        .frame(height: Self.knob)
        .animation(still ? nil : .snappy(duration: 0.18), value: overlap)
        .focusable().focused($focused).focusEffectDisabled()
        .overlay { if focused { Capsule().strokeBorder(.tint.opacity(0.5), lineWidth: 3).padding(-3) } }
        .onMoveCommand { direction in
            if direction == .left { set(Overlap.step(overlap, by: -1)) } else if direction == .right { set(Overlap.step(overlap, by: 1)) }
        }
        .help("Left is quicker, right is smoother")
        .accessibilityElement().accessibilityLabel("Overlap")
        .accessibilityValue("\(Overlap.name(overlap)), \(Overlap.percent(overlap))")
        .accessibilityAdjustableAction { set(Overlap.step(overlap, by: $0 == .increment ? 1 : -1)) }
    }

    private func set(_ value: Double) {
        guard value != overlap else { return }
        overlap = value
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

/// Past the end of the slider: as smooth as it goes, however long it takes.
struct MaximumButton: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "infinity").font(.title2.weight(.medium))
                .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(Color(white: 0.35)))
                .frame(width: 52, height: 52)
                .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.white), in: .circle)
                .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(isOn ? "Turn Maximum Off" : "Maximum: 90% overlap, however long it takes")
        .accessibilityLabel("Maximum").accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
