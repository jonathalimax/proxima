import SwiftUI
import AppKit
import ProximaCore

/// Content of the Proxima menu-bar item (native menu style).
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let running = model.status.isRunning
        Text(running ? "Proxima — listening on :\(String(model.status.port))" : "Proxima — stopped")

        Button(running ? "Stop Proxy" : "Start Proxy") { Task { await model.toggleProxy() } }
            .shortcut(Shortcuts.toggleProxy)

        Toggle("Use as macOS System Proxy", isOn: Binding(
            get: { model.systemProxyOn },
            set: { model.setSystemProxy($0) }))
            .shortcut(Shortcuts.systemProxy)
            .disabled(!running)

        Menu("Network: \(model.rules.throttle.name)") {
            ForEach(ThrottleProfile.presets) { p in
                Button { model.setThrottle(p) } label: {
                    if p == model.rules.throttle { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
        }

        Divider()

        let t = model.stats.today
        Text("Today: \(t.requests) requests · \(t.mapLocal) mocked · \(t.delayed) slowed")
        Text("Helped \(model.stats.assists) times so far")

        Divider()

        Button("Open Proxima") { show(nil) }
        Button("Insights & Tips…") { show(.insights) }

        Toggle("Launch at Login", isOn: Binding(
            get: { model.launchAtLogin },
            set: { model.setLaunchAtLogin($0) }))

        Divider()

        Button("Quit Proxima") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func show(_ item: SidebarItem?) {
        if let item { model.sidebar = item }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
