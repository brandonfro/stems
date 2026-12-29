import SwiftUI

/// The one program is both the app and the `stems` command, which the script in Resources starts with --cli.
@main enum Main {
    static func main() { if CLI.isRunning { CLI.start() } else { StemsApp.main() } }
}

struct StemsApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Stems", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 760, idealWidth: 1080, minHeight: 520, idealHeight: 760)
                .onOpenURL { model.open($0) }
                #if DEBUG
                // For checking the app from a script: -open <file> [-option <id>] [-split], -record <seconds>, or -project <song> [-play].
                // Add -dark to see it in the dark.
                .task {
                    let defaults = UserDefaults.standard
                    if CommandLine.arguments.contains("-dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
                    if let models = defaults.string(forKey: "download") {                 // -download <model,model>, with -support <empty folder>
                        model.setup.picked = Set(models.split(separator: ",").map(String.init))
                        await model.setup.start()
                        return
                    }
                    if let seconds = Double(defaults.string(forKey: "record") ?? "") {     // -record <seconds>
                        model.record()
                        try? await Task.sleep(for: .seconds(seconds))
                        model.stopRecording()
                        return
                    }
                    if CommandLine.arguments.contains("-menus") {                         // prints every menu item
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(4))
                            @MainActor func list(_ menu: NSMenu, _ depth: Int) {
                                menu.delegate?.menuNeedsUpdate?(menu)
                                for item in menu.items where !item.isSeparatorItem {
                                    let keys = item.keyEquivalent.isEmpty ? "" : "  [\(item.keyEquivalentModifierMask.rawValue >> 17) \(item.keyEquivalent.debugDescription)]"
                                    print(String(repeating: "  ", count: depth) + item.title + (item.isEnabled ? "" : "  (off)") + keys)
                                    if let sub = item.submenu { list(sub, depth + 1) }
                                }
                            }
                            if let menu = NSApp.mainMenu { list(menu, 0) }
                            fflush(stdout)
                        }
                    }
                    if let song = defaults.string(forKey: "project") {                    // -project <song>
                        if let project = model.projects.first(where: { $0.song == song }) { model.open(project) }
                        // -view <from,to> zooms in, -loop <from,to> sets a loop.
                        func pair(_ name: String) -> [Double]? { defaults.string(forKey: name).map { $0.split(separator: ",").compactMap { Double($0) } }.flatMap { $0.count == 2 ? $0 : nil } }
                        if let loop = pair("loop") { model.player.setLoop(Loop(start: loop[0], end: loop[1])) }
                        if let view = pair("view") { model.timeline.show(view[0], view[1]) }
                        if CommandLine.arguments.contains("-play") { model.player.toggle() }
                        if let path = defaults.string(forKey: "save") { await model.save(to: URL(filePath: path)) }      // -save <file.stem>
                        return
                    }
                    guard let path = defaults.string(forKey: "open") else { return }
                    while model.options.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                    model.open(URL(filePath: path))
                    if let option = defaults.string(forKey: "option") { model.choice = option }
                    if let overlap = Double(defaults.string(forKey: "overlap") ?? "") { model.overlap = overlap }
                    if CommandLine.arguments.contains("-split") { await model.split() }
                }
                #endif
        }
        .windowResizability(.contentMinSize)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .newItem) { FileCommands(model: model) }
            CommandMenu("Split") { SplitCommands(model: model) }
            CommandMenu("Mix") { MixCommands(model: model) }
        }
    }
}
