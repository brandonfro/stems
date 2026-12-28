import SwiftUI

// Every action on screen is also in the menu bar. These are views, so they follow the model as it changes.

/// File: getting audio in, and what can be done with the open project.
struct FileCommands: View {
    let model: AppModel

    var body: some View {
        let busy = model.phase == .recording || model.phase == .splitting
        Button("New Split") { model.close() }.keyboardShortcut("n").disabled(model.phase != .ready && model.phase != .done)
        Button("Open…") { model.chooseFile() }.keyboardShortcut("o").disabled(busy || !model.engineReady)
        Menu("Open Project") {
            ForEach(model.projects) { project in
                Button("\(project.song): \(project.option)") { model.open(project) }
            }
        }
        .disabled(busy || model.projects.isEmpty || !model.engineReady)
        if model.phase == .recording {
            Button("Stop Recording") { model.stopRecording() }.keyboardShortcut("r")
        } else {
            Button("Record System Audio") { model.record() }.keyboardShortcut("r").disabled(busy || !model.engineReady)
        }
        Divider()
        Button("Show in Finder") { model.showInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.phase != .done)
        Button(model.selected.isEmpty ? "Bounce…" : "Bounce Selected Tracks…") { model.bounce() }.keyboardShortcut("b").disabled(model.phase != .done || model.isBouncing)
        Button(model.selected.isEmpty ? "Export Stems…" : "Export Selected Stems…") { model.exportStems() }.keyboardShortcut("e", modifiers: [.command, .shift]).disabled(model.phase != .done)
        Button("Export to Logic…") { model.exportToLogic() }.keyboardShortcut("e").disabled(model.phase != .done)
        Button("Move to Trash") { if let project = model.current { model.trash(project) } }
            .keyboardShortcut(.delete).disabled(model.phase != .done || model.current == nil)
        if !model.engineReady {
            Divider()
            Button("Download Engine") { Task { await model.setUpEngine() } }.disabled(model.needsUV || model.setupStep != nil)
        }
    }
}

/// Split: which way to split, and starting or stopping it.
struct SplitCommands: View {
    @Bindable var model: AppModel

    var body: some View {
        Picker("Stems", selection: $model.choice) {
            ForEach(model.options) { option in Text(option.name).tag(option.id) }
        }
        .pickerStyle(.inline).disabled(model.phase != .ready)
        Divider()
        Button("Split") { Task { await model.split() } }.keyboardShortcut(.return).disabled(model.phase != .ready)
        Button("Cancel") { model.cancel() }.keyboardShortcut(".").disabled(model.phase != .splitting)
        Button("Split Again") { model.again() }.disabled(model.phase != .done || model.source == nil)
    }
}

/// Mix: playback, and each stem's mute, solo and volume.
struct MixCommands: View {
    @Bindable var model: AppModel

    var body: some View {
        let player = model.player
        let open = model.phase == .done
        Button(player.isPlaying ? "Pause" : "Play") { player.toggle() }.keyboardShortcut(open ? KeyboardShortcut(.space, modifiers: []) : nil).disabled(!open)
        Button("Go to Beginning") { player.seek(to: 0) }.keyboardShortcut(open ? KeyboardShortcut(.return, modifiers: []) : nil).disabled(!open)
        Button("Back 10 Seconds") { player.seek(to: player.position - 10) }.keyboardShortcut(.leftArrow).disabled(!open)
        Button("Forward 10 Seconds") { player.seek(to: player.position + 10) }.keyboardShortcut(.rightArrow).disabled(!open)
        Divider()
        if open {
            ForEach(model.stems) { stem in
                Menu(stem.title) {
                    Toggle("Select", isOn: Binding(get: { model.selected.contains(stem.name) }, set: { _ in model.selected.formSymmetricDifference([stem.name]) }))
                    Toggle("Mute", isOn: Binding(get: { player.muted.contains(stem.name) }, set: { _ in player.toggleMute(stem.name) }))
                    Toggle("Solo", isOn: Binding(get: { player.soloed.contains(stem.name) }, set: { _ in player.toggleSolo(stem.name) }))
                    Divider()
                    Button("Louder") { player.setVolume(player.volume(stem.name) + 0.1, for: stem.name) }.disabled(player.volume(stem.name) >= 1)
                    Button("Quieter") { player.setVolume(player.volume(stem.name) - 0.1, for: stem.name) }.disabled(player.volume(stem.name) <= 0)
                }
            }
            Divider()
        }
        Toggle("Show Quiet Stems", isOn: $model.showsQuiet)
            .disabled(!open || !model.stems.contains(where: \.isQuiet) || model.stems.allSatisfy(\.isQuiet))
    }
}
