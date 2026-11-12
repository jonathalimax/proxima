import SwiftUI
import AppKit

struct BodyView: View {
    let data: Data
    let contentType: String?
    let identity: String

    enum Mode: String, CaseIterable { case pretty = "Pretty", raw = "Raw", hex = "Hex" }
    @State private var mode: Mode = .pretty
    @State private var rendered = AttributedString()
    @State private var note: String?
    @State private var tree: JSONNode?
    /// Bumped every time `tree` is replaced, so the text view redraws exactly when its document changes.
    @State private var treeVersion = 0
    @State private var collapsed: Set<String> = []

    private struct Key: Hashable { let identity: String; let count: Int; let mode: Mode }

    private var isImage: Bool {
        (contentType ?? "").lowercased().hasPrefix("image/") && !(contentType ?? "").contains("svg")
    }

    var body: some View {
        if data.isEmpty {
            ContentUnavailableView("No body", systemImage: "tray")
        } else if isImage, let img = NSImage(data: data) {
            VStack(spacing: 8) {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: img).resizable().scaledToFit()
                        .frame(maxWidth: max(img.size.width, 1), maxHeight: max(img.size.height, 1))
                        .padding(16)
                }
                Text("\(Int(img.size.width)) × \(Int(img.size.height)) · \(Fmt.bytes(data.count))")
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
            }
        } else {
            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    if mode == .pretty, let tree {
                        Button { collapsed = Set(JSONFlatten.containerPaths(tree).filter { $0 != "$" }) } label: {
                            Label("Collapse all", systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                        .buttonStyle(.borderless).controlSize(.small).help("Fold every object and array")
                        Button { collapsed = [] } label: {
                            Label("Expand all", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        .buttonStyle(.borderless).controlSize(.small).help("Unfold everything")
                    }
                    Spacer()
                    Text(Fmt.bytes(data.count)).font(.caption).foregroundStyle(.secondary)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(data: data, encoding: .utf8) ?? "", forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).help("Copy body")
                }
                .padding(.horizontal, 16).padding(.vertical, 6)
                if mode == .pretty, let tree {
                    JSONTreeView(root: tree, collapsed: $collapsed, token: treeVersion)
                } else {
                ScrollView(.vertical) {
                    Text(rendered)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                }
            }
            .task(id: Key(identity: identity, count: data.count, mode: mode)) { render() }
        }
    }

    private func render() {
        let limit = 300_000
        let slice = data.prefix(limit)
        note = data.count > limit ? "Showing first \(limit / 1000) KB" : nil
        tree = nil
        switch mode {
        case .hex:
            rendered = AttributedString(Self.hexDump(Data(slice.prefix(8192))))
        case .raw:
            rendered = AttributedString(String(data: Data(slice), encoding: .utf8) ?? Self.hexDump(Data(slice.prefix(8192))))
        case .pretty:
            guard String(data: Data(slice), encoding: .utf8) != nil else {
                rendered = AttributedString(Self.hexDump(Data(slice.prefix(8192))))
                note = "Binary — showing hex"
                return
            }
            if data.count <= limit, data.count <= 2_000_000, var parser = Optional(JSONTreeParser(data)), let node = parser.parse() {
                tree = node
                treeVersion += 1
                collapsed = []
                return
            }
            if data.count <= limit,
               let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
               let out = try? JSONSerialization.data(withJSONObject: obj,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]),
               let text = String(data: out, encoding: .utf8) {
                rendered = JSONHighlighter.attributed(text)
            } else {
                rendered = AttributedString(String(data: Data(slice), encoding: .utf8) ?? "")
            }
        }
    }

    static func hexDump(_ d: Data) -> String {
        var lines: [String] = []
        let bytes = [UInt8](d)
        var i = 0
        while i < bytes.count {
            let chunk = bytes[i..<min(i + 16, bytes.count)]
            let hex = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = String(chunk.map { $0 >= 32 && $0 < 127 ? Character(UnicodeScalar($0)) : "." })
            lines.append(String(format: "%08x  ", i) + hex.padding(toLength: 47, withPad: " ", startingAt: 0) + "  " + ascii)
            i += 16
        }
        return lines.joined(separator: "\n")
    }
}

enum JSONHighlighter {
    static let key = Color(red: 0.30, green: 0.45, blue: 1.0)
    static let string = Color(red: 0.16, green: 0.62, blue: 0.36)
    static let number = Color.orange
    static let keyword = Color(red: 0.72, green: 0.30, blue: 0.85)

    static func attributed(_ text: String) -> AttributedString {
        var out = AttributedString()
        var plain = ""
        let chars = Array(text)
        let n = chars.count
        var i = 0

        func flush() {
            if !plain.isEmpty { out.append(AttributedString(plain)); plain = "" }
        }
        func emit(_ s: String, _ color: Color) {
            flush()
            var a = AttributedString(s)
            a.foregroundColor = color
            out.append(a)
        }

        while i < n {
            let c = chars[i]
            if c == "\"" {
                var j = i + 1
                while j < n {
                    if chars[j] == "\\" { j += 2; continue }
                    if chars[j] == "\"" { break }
                    j += 1
                }
                let end = min(j, n - 1)
                var k = end + 1
                while k < n, chars[k] == " " { k += 1 }
                let isKey = k < n && chars[k] == ":"
                emit(String(chars[i...end]), isKey ? key : string)
                i = end + 1
            } else if c == "-" || c.isNumber {
                var j = i + 1
                while j < n, chars[j].isNumber || ".eE+-".contains(chars[j]) { j += 1 }
                emit(String(chars[i..<j]), number)
                i = j
            } else if c.isLetter {
                var j = i + 1
                while j < n, chars[j].isLetter { j += 1 }
                let word = String(chars[i..<j])
                if word == "true" || word == "false" || word == "null" { emit(word, keyword) } else { plain += word }
                i = j
            } else {
                plain.append(c)
                i += 1
            }
        }
        flush()
        return out
    }
}
