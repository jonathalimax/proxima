import SwiftUI
import ProximaCore

@main
struct ProximaApp: App {
    @State private var model = AppModel()
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Proxima", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1020, minHeight: 640)
                .task { await model.autoStartOnce() }
        }
        .defaultSize(width: 1320, height: 800)
        .commands { commands }

        Window("Keyboard Shortcuts", id: "shortcuts") { ShortcutsView() }
            .defaultSize(width: 620, height: 640)

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarContent().environment(model)
        } label: {
            Image(systemName: model.status.isRunning ? "dot.radiowaves.left.and.right" : "pause.circle")
        }
        .menuBarExtraStyle(.menu)
    }

    @CommandsBuilder
    private var commands: some Commands {
        CommandGroup(replacing: .textEditing) {
            Button("Filter / Find") {
                // Inside a JSON view or editor, ⌘F searches that text; everywhere else it focuses the screen's filter.
                if let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.usesFindBar {
                    let item = NSMenuItem(); item.tag = NSTextFinder.Action.showFindInterface.rawValue
                    text.performTextFinderAction(item)
                } else {
                    model.focusSearch()
                }
            }.shortcut(Shortcuts.find)
        }

        CommandMenu("Go") {
            Button("Proxied Domains") { model.sidebar = .proxied }.shortcut(Shortcuts.goDomains)
            Button("Map Local") { model.sidebar = .mapLocal }.shortcut(Shortcuts.goMapLocal)
            Button("Delay & Throttle") { model.sidebar = .delay }.shortcut(Shortcuts.goDelay)
            Button("Insights") { model.sidebar = .insights }.shortcut(Shortcuts.goInsights)
            Button("Setup") { model.sidebar = .setup }.shortcut(Shortcuts.goSetup)
            Divider()
            Button("All Traffic") { model.sidebar = .all }.shortcut(Shortcuts.goTraffic)
            Button("Discovered") { model.sidebar = .discovered }.shortcut(Shortcuts.goDiscovered)
        }

        CommandMenu("Traffic") {
            Button(model.clearScopeTitle) { model.clear() }.shortcut(Shortcuts.clear)
            Button(model.isRecording ? "Pause Recording" : "Resume Recording") { model.isRecording.toggle() }
                .shortcut(Shortcuts.pause)
            Button("Jump to Latest") { model.jumpToLatestToken += 1 }.shortcut(Shortcuts.jumpToLatest)
            Toggle("Newest First", isOn: Binding(get: { model.newestFirst }, set: { model.newestFirst = $0 }))
                .shortcut(Shortcuts.newestFirst)
            Toggle("Errors Only", isOn: Binding(get: { model.quickFilter == .errors },
                                                set: { model.quickFilter = $0 ? .errors : .all }))
                .shortcut(Shortcuts.errorsOnly)
            Menu("Filter by Type") {
                ForEach(Array(ResourceType.allCases.enumerated()), id: \.offset) { i, type in
                    Button(type.rawValue) { model.typeFilter = type }
                        .shortcut(Shortcuts.typeFilter(i))
                }
            }
            Divider()
            Button("Retry Request") { if let f = model.selectedFlow { model.retry(f) } }
                .shortcut(Shortcuts.retry).disabled(model.selectedFlow?.canRetry != true)
            Button("Edit & Retry…") { if let f = model.selectedFlow { model.beginEditAndRetry(f) } }
                .shortcut(Shortcuts.editRetry).disabled(model.selectedFlow?.canRetry != true)
            Divider()
            Button("Copy URL") { if let f = model.selectedFlow { model.copyToPasteboard(f.url) } }
                .shortcut(Shortcuts.copyURL).disabled(model.selectedFlow == nil)
            Button("Copy cURL") { if let f = model.selectedFlow { model.copyToPasteboard(f.curlCommand) } }
                .shortcut(Shortcuts.copyCurl).disabled(model.selectedFlow == nil)
            Button("Map Local from Selected Request") { if let f = model.selectedFlow { model.mapLocal(from: f) } }
                .shortcut(Shortcuts.mapLocalFromRequest)
                .disabled(model.selectedFlow?.state != .completed)
            Button("Delay Selected Request’s Domain") { if let f = model.selectedFlow { model.delayHost(of: f) } }
                .shortcut(Shortcuts.delayDomain).disabled(model.selectedFlow == nil)
            Divider()
            Toggle("Show Proxima in Menu Bar", isOn: $showMenuBarIcon)
        }

        CommandMenu("Proxy") {
            Button(model.status.isRunning ? "Stop Proxy" : "Start Proxy") { Task { await model.toggleProxy() } }
                .shortcut(Shortcuts.toggleProxy)
            Toggle("Use as macOS System Proxy", isOn: Binding(get: { model.systemProxyOn }, set: { model.setSystemProxy($0) }))
                .shortcut(Shortcuts.systemProxy)
                .disabled(!model.status.isRunning)
            Menu("Network Speed") {
                ForEach(Array(ThrottleProfile.presets.enumerated()), id: \.offset) { i, p in
                    Button { model.setThrottle(p) } label: {
                        if p == model.rules.throttle { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                    }
                    .shortcut(Shortcuts.throttle(i))
                }
            }
        }

        CommandMenu("Rules") {
            Button("New Rule") { model.newRule() }.shortcut(Shortcuts.newRule)
            Button("Duplicate Rule") { model.duplicateSelectedRule() }.shortcut(Shortcuts.duplicateRule)
            Button("Enable / Disable Rule") { model.toggleSelectedRule() }.shortcut(Shortcuts.toggleRule)
            Button("Delete Rule") { model.deleteSelectedRule() }.shortcut(Shortcuts.deleteRule)
            Divider()
            Button("Format JSON") { model.formatJSONToken += 1 }.shortcut(Shortcuts.formatJSON)
        }

        CommandGroup(after: .help) {
            Button("Keyboard Shortcuts") { openWindow(id: "shortcuts") }.shortcut(Shortcuts.cheatSheet)
        }
    }
}
