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
        Button(model.current?.isFile == true ? "Save" : "Save…") { model.save() }.keyboardShortcut("s").disabled(model.phase != .done || model.isSaving)
        Button("Save As…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.phase != .done || model.isSaving)
        Divider()
        Button("Show in Finder") { model.showInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.phase != .done)
        Button(model.selected.isEmpty ? "Bounce…" : "Bounce Selected Tracks…") { model.bounce() }.keyboardShortcut("b").disabled(model.phase != .done || model.isBouncing)
        Button(model.selected.isEmpty ? "Export Stems…" : "Export Selected Stems…") { model.exportStems() }.keyboardShortcut("e", modifiers: [.command, .shift]).disabled(model.phase != .done)
        Button("Export to Logic…") { model.exportToLogic() }.keyboardShortcut("e").disabled(model.phase != .done)
        Button("Export to Ableton Live…") { model.exportToAbleton() }.disabled(model.phase != .done)
        Button("Move to Trash") { if let project = model.current { model.trash(project) } }
            .keyboardShortcut(.delete).disabled(model.phase != .done || model.current == nil)
        if !Engine.isInside { Divider() }
        if !Engine.isInside { Button("Models…") { model.player.pause(); model.setup.look(); model.setup.isShown = true }.disabled(busy || !model.engineReady) }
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
        Group {
            Button("Quicker") { model.overlap = Overlap.step(model.overlap, by: -1) }.disabled(model.overlap == Overlap.least)
            Button("Smoother") { model.overlap = Overlap.step(model.overlap, by: 1) }.disabled(model.overlap >= Overlap.most)
            Toggle("Maximum", isOn: Binding(get: { model.overlap == Overlap.maximum }, set: { _ in model.toggleMaximum() }))
            Button("Reset Overlap") { if let option = model.option { model.overlap = option.overlap } }.disabled(model.overlap == model.option?.overlap)
            Divider()
            Toggle("Normalize", isOn: $model.normalizes)
            Toggle("Clean Up Afterwards", isOn: $model.cleansUp)
        }
        .disabled(model.phase != .ready)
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
        Button("Go to Beginning") { model.goToBeginning() }.keyboardShortcut(open ? KeyboardShortcut(.return, modifiers: []) : nil).disabled(!open)
        Button("Back 10 Seconds") { model.skip(-10) }.keyboardShortcut(open ? KeyboardShortcut(",", modifiers: []) : nil).disabled(!open)
        Button("Forward 10 Seconds") { model.skip(10) }.keyboardShortcut(open ? KeyboardShortcut(".", modifiers: []) : nil).disabled(!open)
        Divider()
        Toggle("Loop", isOn: Binding(get: { player.loop?.isOn == true }, set: { _ in model.toggleLoop() }))
            .keyboardShortcut(open ? KeyboardShortcut("c", modifiers: []) : nil).disabled(!open)
        Button("Start Loop at Playhead") { player.setLoopStart() }.disabled(!open)
        Button("End Loop at Playhead") { player.setLoopEnd() }.disabled(!open)
        Button("Remove Loop") { player.setLoop(nil) }.disabled(!open || player.loop == nil)
        Divider()
        Button("Zoom In") { model.timeline.zoom(by: 1.5, playhead: player.position) }.keyboardShortcut(.rightArrow).disabled(!open || !model.timeline.canZoomIn)
        Button("Zoom Out") { model.timeline.zoom(by: 1 / 1.5, playhead: player.position) }.keyboardShortcut(.leftArrow).disabled(!open || !model.timeline.isZoomed)
        Button(player.loop?.isOn == true && !model.timeline.isZoomed ? "Zoom to Loop" : "Show Whole Song") { model.zoomToFit() }
            .keyboardShortcut(open ? KeyboardShortcut("z", modifiers: []) : nil).disabled(!open)
        Button("Taller Tracks") { model.stepHeight(1) }.keyboardShortcut(.upArrow).disabled(!open || !model.canGrow)
        Button("Shorter Tracks") { model.stepHeight(-1) }.keyboardShortcut(.downArrow).disabled(!open || !model.canShrink)
        Divider()
        Toggle("Show Clean Up", isOn: $model.showsCleanup).disabled(!open)
        Button(model.selected.isEmpty ? "Clean Up All Stems" : "Clean Up Selected Stems") { model.cleanUp() }.disabled(!open || model.isCleaning || model.cleaner == nil)
        Button("Back to Original") { model.removeCleanup() }.disabled(!open || model.isCleaning || !model.cleanupTargets.contains { $0.cleanup != nil })
        Picker("Listen to", selection: Binding(get: { model.listening }, set: { model.listen(to: $0) })) {
            ForEach(AppModel.Listening.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .disabled(!open || model.isCleaning || !model.stems.contains { $0.cleanup != nil })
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
                    Divider()
                    Button("Export to MIDI…") { model.exportMIDI(stem) }.disabled(model.writingMIDI != nil)
                }
            }
            Divider()
        }
        Toggle("Show Quiet Stems", isOn: $model.showsQuiet)
            .disabled(!open || !model.stems.contains(where: \.isQuiet) || model.stems.allSatisfy(\.isQuiet))
    }
}
