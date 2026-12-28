import SwiftUI
import UniformTypeIdentifiers

/// Every split in the sidebar, the open song beside it.
struct ContentView: View {
    @Bindable var model: AppModel
    @State private var dropping = false

    var body: some View {
        NavigationSplitView {
            Library(model: model).navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) { messages }
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.open(url) } }
            }
            return true
        }
    }

    @ViewBuilder private var detail: some View {
        if !model.engineReady {
            SetupView(model: model)
        } else {
            switch model.phase {
            case .empty: start
            case .recording: recording
            case .ready: ready
            case .splitting: splitting
            case .done: MixerView(model: model)
            }
        }
    }

    private var title: String {
        switch model.phase {
        case .empty: "Stems"
        case .recording: "Recording"
        default: model.title
        }
    }

    private var subtitle: String {
        switch model.phase {
        case .empty, .recording: ""
        case .done: "\(model.stems.count) stems, \(AppModel.clock(model.duration))"
        default: AppModel.clock(model.duration)
        }
    }

    @ViewBuilder private var messages: some View {
        if model.problem != nil || model.notice != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let problem = model.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                if let notice = model.notice { Label(notice, systemImage: "info.circle").foregroundStyle(.secondary) }
            }
            .font(.callout).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
        }
    }

    // MARK: nothing open

    private var start: some View {
        ContentUnavailableView {
            Label("Drop an Audio File", systemImage: "waveform")
        } description: {
            Text("Or record what your Mac is playing.")
        } actions: {
            HStack(spacing: 10) {
                Button("Choose File…") { model.chooseFile() }.buttonStyle(.glassProminent)
                Button("Record System Audio") { model.record() }.buttonStyle(.glass)
            }
            .controlSize(.large)
        }
        .background(dropping ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 16))
        .padding(12)
    }

    private var recording: some View {
        VStack(spacing: 28) {
            LiveWaveform(levels: model.levels).frame(maxWidth: 520).frame(height: 120)
            Text(AppModel.clock(model.recordedSeconds)).font(.system(size: 48, weight: .light)).monospacedDigit()
            Button("Stop", systemImage: "stop.fill") { model.stopRecording() }
                .buttonStyle(.glassProminent).tint(.red).controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)
        }
        .padding(40)
    }

    // MARK: a song is open

    private var ready: some View {
        Form {
            Section {
                ForEach(model.options) { option in OptionRow(model: model, option: option) }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            Button { Task { await model.split() } } label: { Text("Split").frame(minWidth: 90) }
                .buttonStyle(.glassProminent).controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)
                .disabled(model.options.isEmpty)
                .padding(.bottom, 20)
        }
    }

    private var splitting: some View {
        VStack(spacing: 14) {
            Text(model.status).font(.headline)
            ProgressView(value: model.progress)
            Text(model.secondsLeft.map { AppModel.about($0) + " left" } ?? " ").foregroundStyle(.secondary).monospacedDigit()
            Button("Cancel") { model.cancel() }.buttonStyle(.glass).controlSize(.large).padding(.top, 10)
        }
        .frame(maxWidth: 340).padding(40)
    }
}

/// The sidebar: every split made so far.
struct Library: View {
    let model: AppModel

    var body: some View {
        // Nothing is selected while the ways to split are on screen, so a click goes back to the mix.
        List(selection: Binding(get: { model.phase == .done ? model.current?.id : nil }, set: { id in
            if let project = model.projects.first(where: { $0.id == id }) { model.open(project) }
        })) {
            ForEach(model.projects) { project in
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.song).fontWeight(.medium).lineLimit(1)
                    Text(project.option).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.vertical, 4)
                .help(project.song)
                .contextMenu {
                    Button("Show in Finder") { model.showInFinder(project) }
                    Button("Move to Trash") { model.trash(project) }
                }
            }
        }
        .overlay { if model.projects.isEmpty { Text("No Splits").foregroundStyle(.secondary) } }
        .disabled(!model.engineReady || model.phase == .recording || model.phase == .splitting)
        .toolbar {
            Menu("New Split", systemImage: "plus") {
                Button("Open Audio File…") { model.chooseFile() }
                Button("Record System Audio") { model.record() }
            }
            .menuIndicator(.hidden).help("New Split")
            .disabled(!model.engineReady || model.phase == .recording || model.phase == .splitting)
        }
    }
}

/// One way to split, with how long it takes for the open song.
struct OptionRow: View {
    let model: AppModel
    let option: SplitOption

    var body: some View {
        let chosen = model.choice == option.id
        Button { model.choice = option.id } label: {
            HStack(spacing: 10) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name)
                    Text(option.stems.map { Stem(name: $0, url: URL(filePath: "/")).title }.joined(separator: ", "))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Text(AppModel.about(model.estimate(option))).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(option.detail)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// What is being recorded, newest at the right.
struct LiveWaveform: View {
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            let columns = Bars.count(in: size.width)
            let shown = levels.suffix(columns)
            context.fill(Bars.path(columns, in: size) { column in
                let index = column - (columns - shown.count)
                return index < 0 ? 0 : shown[shown.startIndex + index]
            }, with: .color(.red))
        }
        .accessibilityLabel("Level")
    }
}

/// First run: the engine is a Python environment that is downloaded once.
struct SetupView: View {
    let model: AppModel

    var body: some View {
        ContentUnavailableView {
            Label("Set Up Stems", systemImage: "waveform")
        } description: {
            if let step = model.setupStep {
                Text(step)
            } else if model.needsUV {
                Text("Stems builds its engine with uv. Install it in Terminal, then open Stems again.")
                Text("brew install uv").font(.body.monospaced()).textSelection(.enabled)
            } else {
                Text("Stems downloads its separation engine once, about 1 GB.")
            }
        } actions: {
            if model.setupStep != nil {
                ProgressView().controlSize(.small)
            } else if !model.needsUV {
                Button("Download") { Task { await model.setUpEngine() } }.buttonStyle(.glassProminent).controlSize(.large)
            }
        }
    }
}
