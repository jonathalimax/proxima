import SwiftUI

@main
struct ProximaApp: App {
    @State private var model = AppModel()
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true

    var body: some Scene {
        Window("Proxima", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1020, minHeight: 640)
                .task { await model.autoStartOnce() }
        }
        .defaultSize(width: 1320, height: 800)
        .commands {
            CommandMenu("Traffic") {
                Button("Clear Traffic") { model.clear() }
                    .keyboardShortcut("k", modifiers: .command)
                Button(model.isRecording ? "Pause Recording" : "Resume Recording") { model.isRecording.toggle() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Divider()
                Toggle("Show Proxima in Menu Bar", isOn: $showMenuBarIcon)
            }
        }

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarContent().environment(model)
        } label: {
            Image(systemName: model.status.isRunning ? "dot.radiowaves.left.and.right" : "pause.circle")
        }
        .menuBarExtraStyle(.menu)
    }
}
