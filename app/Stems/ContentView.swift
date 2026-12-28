import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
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
            if let notice = model.notice {
                Text(notice).foregroundStyle(.secondary).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .bottom], 20)
            }
            if let problem = model.problem {
                Text(problem).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .bottom], 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.open(url) } }
            }
            return true
        }
    }

    // MARK: nothing open

    private var start: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(dropping ? .primary : .secondary)
                Text("Drop an audio file").font(.title2)
                HStack(spacing: 10) {
                    Button("Choose File…") { model.chooseFile() }.buttonStyle(.borderedProminent)
                    Button("Record System Audio") { model.record() }
                }
                .controlSize(.large)
            }
            .padding(.horizontal, 20).padding(.vertical, 36)
            .frame(maxHeight: model.projects.isEmpty ? .infinity : nil)
            if !model.projects.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.projects) { project in ProjectRow(model: model, project: project) }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 10)
                }
            }
        }
    }

    private var recording: some View {
        VStack(spacing: 16) {
            Spacer()
            Text(AppModel.clock(model.recordedSeconds)).font(.system(size: 52, weight: .light)).monospacedDigit()
            LevelBar(level: model.level).frame(width: 220, height: 6)
            Button("Stop") { model.stopRecording() }.buttonStyle(.borderedProminent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
            Spacer()
        }
        .padding(20)
    }

    // MARK: a song is open

    private var ready: some View {
        VStack(alignment: .leading, spacing: 0) {
            SongHeader(model: model, closable: true)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.options) { option in
                        Button { model.choice = option.id } label: {
                            HStack(spacing: 10) {
                                Image(systemName: model.choice == option.id ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(model.choice == option.id ? Color.accentColor : .secondary)
                                Text(option.name)
                                Spacer()
                                Text(AppModel.about(model.estimate(option))).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.vertical, 10).padding(.horizontal, 20)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(option.detail + " " + option.stems.map { Stem(name: $0, url: URL(filePath: "/")).title }.joined(separator: ", ") + ".")
                    }
                }
            }
            HStack {
                Spacer()
                Button("Split") { Task { await model.split() } }.buttonStyle(.borderedProminent).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
    }

    private var splitting: some View {
        VStack(alignment: .leading, spacing: 0) {
            SongHeader(model: model, closable: false)
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                ProgressView(value: model.progress)
                HStack {
                    Text(model.status)
                    Spacer()
                    if let left = model.secondsLeft { Text(AppModel.about(left) + " left").foregroundStyle(.secondary).monospacedDigit() }
                }
            }
            .padding(.horizontal, 20)
            Spacer()
            HStack { Spacer(); Button("Cancel") { model.cancel() }.controlSize(.large) }.padding(20)
        }
    }
}

/// The open song's name and length.
struct SongHeader: View {
    let model: AppModel
    let closable: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(model.title).font(.title3).lineLimit(1).truncationMode(.middle)
            Text(AppModel.clock(model.duration)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            if closable {
                Button { model.close() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Close this song")
            }
        }
        .padding(20)
    }
}

/// A split made earlier. Click to open it.
struct ProjectRow: View {
    let model: AppModel
    let project: Project
    @State private var hovering = false

    var body: some View {
        Button { model.open(project) } label: {
            HStack(spacing: 10) {
                Text(project.song).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(project.option).foregroundStyle(.secondary)
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Show in Finder") { model.showInFinder(project) }
            Button("Move to Trash") { model.trash(project) }
        }
    }
}

struct LevelBar: View {
    let level: Float

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(.primary).frame(width: box.size.width * CGFloat(min(1, max(0, level))))
            }
        }
        .accessibilityLabel("Level")
    }
}

/// First run: the engine is a Python environment that is downloaded once.
struct SetupView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(.secondary)
            if let step = model.setupStep {
                ProgressView().controlSize(.small)
                Text(step)
            } else if model.needsUV {
                Text("Stems builds its engine with uv. Install it in Terminal, then open Stems again.")
                    .multilineTextAlignment(.center)
                Text("brew install uv").font(.body.monospaced()).textSelection(.enabled)
            } else {
                Text("Stems downloads its separation engine once, about 1 GB.").multilineTextAlignment(.center)
                Button("Download") { Task { await model.setUpEngine() } }.buttonStyle(.borderedProminent).controlSize(.large)
            }
            Spacer()
        }
        .padding(40)
    }
}
