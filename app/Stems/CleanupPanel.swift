import SwiftUI

/// Beside the tracks: how to clean up the selected stems, or all of them, and hearing what that did.
struct CleanupPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        let targets = model.cleanupTargets, cleaned = targets.filter { $0.cleanup != nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clean Up").font(.headline)
                    Text(targets.count == model.stems.count ? "All stems" : targets.map(\.title).joined(separator: ", ")).foregroundStyle(.secondary)
                }
                Picker("Preset", selection: Binding(get: { model.cleanup.preset }, set: { model.cleanup = Cleanup(preset: $0) })) {
                    Text(Cleanup.automatic.preset).tag(Cleanup.automatic.preset)
                    Divider()
                    ForEach(model.cleaner?.presets ?? [], id: \.name) { Text($0.name).tag($0.name) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Listen to", selection: Binding(get: { model.listening }, set: { model.listen(to: $0) })) {
                        ForEach(AppModel.Listening.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .disabled(model.isCleaning || !model.stems.contains { $0.cleanup != nil })
                    Text("Compare by ear. Exports always use the cleaned stems.").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                if model.cleanup.isAutomatic {
                    Text("Gentle on every stem, and stronger on vocals. Choose a preset to adjust it.").foregroundStyle(.secondary)
                } else if let cleaner = model.cleaner {
                    ForEach(cleaner.groups, id: \.self) { ControlGroup(model: model, cleaner: cleaner, name: $0) }
                    Button("Reset to Preset") { model.cleanup.changes = [:] }.disabled(model.cleanup.changes.isEmpty)
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                if model.isCleaning {
                    ProgressView(value: model.cleaningProgress).accessibilityLabel("Cleaning up")
                    Button("Cancel") { model.cancelCleaning() }.buttonStyle(.glass)
                } else {
                    Button { model.cleanUp() } label: { Text("Clean Up").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent).disabled(model.cleaner == nil)
                    Button { model.removeCleanup() } label: { Text("Back to Original").frame(maxWidth: .infinity) }.buttonStyle(.glass).disabled(cleaned.isEmpty)
                }
            }
            .controlSize(.large).padding(16).frame(maxWidth: .infinity).background(.bar)
        }
        .onChange(of: model.cleanupTargets, initial: true) { model.showCleanupOfSelection() }
    }
}

/// One of EasyAudio's sections, closed until asked for.
private struct ControlGroup: View {
    @Bindable var model: AppModel
    let cleaner: Cleaner.Catalog
    let name: String
    @State private var isOpen = false

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(cleaner.controls.filter { $0.group == name }) { control in
                    ControlRow(control: control, title: title(control), value: Binding(get: { cleaner.value(control, in: model.cleanup) }, set: { model.cleanup.changes[control.id] = $0 }))
                }
            }
            .padding(.top, 8)
        } label: {
            Text(name).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect).onTapGesture { isOpen.toggle() }
        }
    }

    /// Without the section's name in front, which is already above it.
    private func title(_ control: Cleaner.Control) -> String {
        for start in [name.replacingOccurrences(of: ",", with: "") + " ", name + " "] where control.name.hasPrefix(start) { return String(control.name.dropFirst(start.count)) }
        return control.name
    }
}

private struct ControlRow: View {
    let control: Cleaner.Control
    let title: String
    @Binding var value: Float

    var body: some View {
        if control.isSwitch {
            Toggle(title, isOn: Binding(get: { value > 0.5 }, set: { value = $0 ? 1 : 0 })).toggleStyle(.checkbox)
        } else if !control.choices.isEmpty {
            Picker(title, selection: Binding(get: { Int(value.rounded()) }, set: { value = Float($0) })) {
                ForEach(control.choices.indices, id: \.self) { Text(control.choices[$0]).tag($0) }
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title)
                    Spacer()
                    Text(control.text(value)).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.callout)
                Slider(value: Binding(get: { control.place(value) }, set: { value = control.value(at: $0) }), in: 0...1)
                    .controlSize(.mini).accessibilityLabel(title).accessibilityValue(control.text(value))
            }
        }
    }
}
