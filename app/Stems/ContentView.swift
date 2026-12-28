import SwiftUI
import UniformTypeIdentifiers

/// Every split in the sidebar, the open song beside it.
struct ContentView: View {
    @Bindable var model: AppModel
    @State private var dropping = false

    var body: some View {
        if model.setup.isShown { Welcome(model: model, setup: model.setup) } else { main }
    }

    private var main: some View {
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
        switch model.phase {
        case .empty: start
        case .recording: recording
        case .ready: ready
        case .splitting: splitting
        case .done: MixerView(model: model)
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
        case .done: (model.current?.made.map { $0.summary + ", " } ?? "") + "\(model.stems.count) stems, \(AppModel.clock(model.duration))"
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
            VStack(spacing: 14) {
                Logo(size: 112)
                Text("Drop an Audio File")
            }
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
            if model.files.isEmpty {
                ForEach(model.splits) { row($0) }
            } else {
                Section("Saved") { ForEach(model.files) { row($0) } }
                Section("Splits") { ForEach(model.splits) { row($0) } }
            }
        }
        .overlay { if model.projects.isEmpty { Text("No Splits").foregroundStyle(.secondary) } }
        .disabled(!model.engineReady || model.phase == .recording || model.phase == .splitting)
        .toolbar {
            Menu("New Split", systemImage: "plus") {
                Button("Open…") { model.chooseFile() }
                Button("Record System Audio") { model.record() }
            }
            .menuIndicator(.hidden).help("New Split")
            .disabled(!model.engineReady || model.phase == .recording || model.phase == .splitting)
        }
    }

    private func row(_ project: Project) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(project.song).fontWeight(.medium).lineLimit(1)
            Text(project.option).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            if let made = project.made { Text(made.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(.vertical, 4)
        .help(project.song + (project.made.map { "\nMade with " + $0.summary } ?? ""))
        .contextMenu {
            Button("Show in Finder") { model.showInFinder(project) }
            if project.isFile { Button("Remove from Sidebar") { model.forget(project) } }
            Button("Move to Trash") { model.trash(project) }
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

/// The first start, and File, Models: pick what to download and watch it arrive.
struct Welcome: View {
    let model: AppModel
    @Bindable var setup: Setup

    var body: some View {
        let first = !setup.installed.contains(Download.engine.id)
        VStack(spacing: 0) {
            Logo(size: 96)
            Text(first || setup.isRunning ? "Welcome to Stems" : "Models").font(.largeTitle.bold()).padding(.top, 12)
            Text("Stems splits songs on your Mac. It downloads what it needs once.").foregroundStyle(.secondary).padding(.top, 4)
            VStack(spacing: 0) {
                ForEach([.engine] + Download.models) { item in
                    if item != .engine { Divider().padding(.leading, 44) }
                    DownloadRow(setup: setup, item: item)
                }
            }
            .background(.quinary, in: .rect(cornerRadius: 12))
            .padding(.top, 24)
            footer.padding(.top, 20)
        }
        .frame(maxWidth: 480).padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var footer: some View {
        if setup.isRunning {
            VStack(spacing: 8) {
                ProgressView(value: Double(setup.done), total: Double(max(1, setup.total))).accessibilityLabel("All downloads")
                Text("\(size(setup.done)) of about \(size(setup.total))").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Button("Stop") { setup.stop() }.buttonStyle(.glass).controlSize(.large).padding(.top, 6)
            }
        } else if setup.needsUV {
            VStack(spacing: 6) {
                Text("Stems builds its engine with uv. Install it in Terminal, then open Stems again.")
                Text("brew install uv").font(.body.monospaced()).textSelection(.enabled)
            }
            .multilineTextAlignment(.center)
        } else {
            VStack(spacing: 12) {
                if let problem = setup.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red).textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    if setup.installed.contains(Download.engine.id) {
                        if setup.wanted.isEmpty { done.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction) } else { done.buttonStyle(.glass) }
                    }
                    if !setup.wanted.isEmpty {
                        Button("Download \(size(setup.wanted.reduce(0) { $0 + $1.bytes }))") { Task { await setup.start() } }
                            .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    }
                }
                .controlSize(.extraLarge)
                if !setup.wanted.isEmpty { Text("Models you leave out are downloaded the first time you use them.").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private var done: some View { Button("Start Splitting") { model.finishSetup() } }
    private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
}

/// One download: a checkbox before, a bar during, a checkmark after.
struct DownloadRow: View {
    @Bindable var setup: Setup
    let item: Download

    var body: some View {
        let installed = setup.installed.contains(item.id), running = setup.running?.id == item.id
        HStack(spacing: 12) {
            Group {
                if installed {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Downloaded")
                } else {
                    Toggle("Download \(item.name)", isOn: Binding(get: { item == .engine || setup.picked.contains(item.id) },
                                                                  set: { _ in setup.picked.formSymmetricDifference([item.id]) }))
                        .labelsHidden().disabled(item == .engine || setup.isRunning)
                }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                if running { ProgressView(value: setup.fraction(item)).controlSize(.small).accessibilityLabel(item.name) }
                else { Text(item.detail).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Text(running ? setup.fraction(item).formatted(.percent.precision(.fractionLength(0))) : (item == .engine ? "about " : "") + item.bytes.formatted(.byteCount(style: .file)))
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(height: 38)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

/// The app's own icon.
struct Logo: View {
    let size: CGFloat

    var body: some View {
        // By name: NSApp.applicationIconImage can be a saved copy of an older icon.
        Image(nsImage: NSImage(named: "StemsIcon") ?? NSApp.applicationIconImage).resizable().frame(width: size, height: size).accessibilityHidden(true)
    }
}
