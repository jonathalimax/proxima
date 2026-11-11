import SwiftUI

/// Cheat-sheet window (⌘/ or Help → Keyboard Shortcuts).
struct ShortcutsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Tip: hover any button, tab or sidebar item to see its shortcut.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(Array(Shortcuts.groups.enumerated()), id: \.offset) { _, g in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(g.title).font(.headline)
                        ForEach(Array(g.items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                Text(item.keys)
                                    .font(.system(.callout, design: .monospaced).weight(.medium))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                                    .frame(minWidth: 110, alignment: .leading)
                                Text(item.text).foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 580, minHeight: 540)
    }
}
