import SwiftUI

@main struct StemsApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Stems", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 620, idealWidth: 900, minHeight: 520, idealHeight: 620)
                .onOpenURL { model.open($0) }
                #if DEBUG
                // For checking the app from a script: -open <file> [-option <id>] [-split], -record <seconds>, or -project <song>
                .task {
                    let defaults = UserDefaults.standard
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
                        return
                    }
                    guard let path = defaults.string(forKey: "open") else { return }
                    while model.options.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                    model.open(URL(filePath: path))
                    if let option = defaults.string(forKey: "option") { model.choice = option }
                    if CommandLine.arguments.contains("-split") { await model.split() }
                }
                #endif
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) { FileCommands(model: model) }
            CommandMenu("Split") { SplitCommands(model: model) }
            CommandMenu("Mix") { MixCommands(model: model) }
        }
    }
}
