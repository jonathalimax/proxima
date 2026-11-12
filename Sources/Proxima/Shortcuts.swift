import SwiftUI

/// One keyboard shortcut. Single source of truth for the menus, the cheat-sheet and the hover tooltips.
struct AppShortcut {
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let symbol: String

    init(_ char: Character, _ mods: EventModifiers = .command) {
        key = KeyEquivalent(char); modifiers = mods; symbol = String(char).uppercased()
    }
    init(key: KeyEquivalent, symbol: String, _ mods: EventModifiers = .command) {
        self.key = key; modifiers = mods; self.symbol = symbol
    }

    var display: String {
        (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
            + (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "") + symbol
    }
}

enum Shortcuts {
    // Find & navigate
    static let find = AppShortcut("f")
    static let goDomains = AppShortcut("1"), goMapLocal = AppShortcut("2"), goDelay = AppShortcut("3")
    static let goInsights = AppShortcut("4"), goSetup = AppShortcut("5"), goTraffic = AppShortcut("6"), goDiscovered = AppShortcut("7")
    // Traffic
    static let clear = AppShortcut("k")
    static let pause = AppShortcut("r", [.command, .shift])
    static let jumpToLatest = AppShortcut("l")
    static let newestFirst = AppShortcut("n", [.command, .shift])
    static let errorsOnly = AppShortcut("e", [.command, .shift])
    static func typeFilter(_ i: Int) -> AppShortcut { AppShortcut(i < 9 ? Character("\(i + 1)") : "0", [.command, .option]) }
    static let retry = AppShortcut("r")
    static let editRetry = AppShortcut("r", [.command, .option])
    static let copyURL = AppShortcut("c", [.command, .option])
    static let copyCurl = AppShortcut("c", [.command, .option, .shift])
    static let mapLocalFromRequest = AppShortcut("m", [.command, .shift])
    static let delayDomain = AppShortcut("d", [.command, .shift])
    // Proxy
    static let toggleProxy = AppShortcut("p", [.command, .shift])
    static let systemProxy = AppShortcut("s", [.command, .shift])
    static func throttle(_ i: Int) -> AppShortcut { AppShortcut(Character("\(i)"), [.control, .command]) }
    // Rules
    static let newRule = AppShortcut("n")
    static let duplicateRule = AppShortcut("d")
    static let toggleRule = AppShortcut("e")
    static let deleteRule = AppShortcut(key: .delete, symbol: "⌫", [.command, .shift])
    static let formatJSON = AppShortcut("j", [.command, .shift])
    // General
    static let cheatSheet = AppShortcut("/")

    /// Rows for the cheat-sheet window.
    static let groups: [(title: String, items: [(keys: String, text: String)])] = [
        ("Find & Navigate", [
            (find.display, "Filter the current screen (traffic, rules, domains, Discovered) — or find inside a JSON editor"),
            (goDomains.display, "Proxied Domains"), (goMapLocal.display, "Map Local"), (goDelay.display, "Delay & Throttle"),
            (goInsights.display, "Insights"), (goSetup.display, "Setup"), (goTraffic.display, "All Traffic"), (goDiscovered.display, "Discovered"),
        ]),
        ("Traffic", [
            (clear.display, "Clear traffic"), (pause.display, "Pause / resume recording"), (jumpToLatest.display, "Jump to latest request"),
            (newestFirst.display, "Newest first on/off"), (errorsOnly.display, "Errors only on/off"),
            ("\(typeFilter(0).display) … 0", "Type filter: All, API, HTML, JS, CSS, Images, Fonts, Media, WS, Other"),
            (retry.display, "Retry the selected request"), (editRetry.display, "Edit & Retry the selected request"),
            (copyURL.display, "Copy URL of the selected request"), (copyCurl.display, "Copy cURL of the selected request"),
            (mapLocalFromRequest.display, "Map Local from the selected request"), (delayDomain.display, "Delay the selected request’s domain"),
        ]),
        ("Proxy", [
            (toggleProxy.display, "Start / stop the proxy"), (systemProxy.display, "Use as macOS system proxy on/off"),
            ("\(throttle(0).display) … 4", "Network speed: No Throttle, Fast 4G, Slow 3G, Edge, Very Bad Network"),
        ]),
        ("Rules", [
            (newRule.display, "New rule (Map Local, or Delay when on that screen)"), (duplicateRule.display, "Duplicate the selected rule"),
            (toggleRule.display, "Enable / disable the selected rule"), (deleteRule.display, "Delete the selected rule"),
            (formatJSON.display, "Format JSON in the Map Local editor"),
        ]),
        ("General", [
            (cheatSheet.display, "This cheat-sheet (also in the Help menu)"), ("⌘Q", "Quit Proxima"),
        ]),
    ]
}

extension View {
    func shortcut(_ s: AppShortcut) -> some View { keyboardShortcut(s.key, modifiers: s.modifiers) }
    /// Tooltip with the shortcut appended.
    func tip(_ text: String, _ s: AppShortcut? = nil) -> some View {
        help(s.map { "\(text)  (\($0.display))" } ?? text)
    }
}
