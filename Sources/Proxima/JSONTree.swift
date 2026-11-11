import SwiftUI
import AppKit

/// Order-preserving JSON tree used for the foldable Pretty view.
indirect enum JSONNode {
    enum ScalarKind { case string, number, bool, null }
    case object([(key: String, value: JSONNode)])
    case array([JSONNode])
    case scalar(String, ScalarKind)      // raw JSON text, e.g. "\"abc\"", "12.5", "true"
}

struct JSONTreeParser {
    private let b: [UInt8]
    private var i = 0
    init(_ data: Data) { b = [UInt8](data) }

    mutating func parse() -> JSONNode? {
        skipWS()
        guard let n = value(depth: 0) else { return nil }
        skipWS()
        return i == b.count ? n : nil
    }

    private mutating func skipWS() { while i < b.count, b[i] == 32 || b[i] == 10 || b[i] == 13 || b[i] == 9 { i += 1 } }

    private mutating func value(depth: Int) -> JSONNode? {
        guard depth < 200, i < b.count else { return nil }
        switch b[i] {
        case UInt8(ascii: "{"): return object(depth: depth)
        case UInt8(ascii: "["): return array(depth: depth)
        case UInt8(ascii: "\""): return string().map { .scalar($0, .string) }
        case UInt8(ascii: "t"): return literal("true", .bool)
        case UInt8(ascii: "f"): return literal("false", .bool)
        case UInt8(ascii: "n"): return literal("null", .null)
        default: return number()
        }
    }

    private mutating func object(depth: Int) -> JSONNode? {
        i += 1
        var items: [(key: String, value: JSONNode)] = []
        skipWS()
        if i < b.count, b[i] == UInt8(ascii: "}") { i += 1; return .object(items) }
        while true {
            skipWS()
            guard i < b.count, b[i] == UInt8(ascii: "\""), let key = string() else { return nil }
            skipWS()
            guard i < b.count, b[i] == UInt8(ascii: ":") else { return nil }
            i += 1; skipWS()
            guard let v = value(depth: depth + 1) else { return nil }
            items.append((key, v))
            skipWS()
            guard i < b.count else { return nil }
            if b[i] == UInt8(ascii: ",") { i += 1; continue }
            if b[i] == UInt8(ascii: "}") { i += 1; return .object(items) }
            return nil
        }
    }

    private mutating func array(depth: Int) -> JSONNode? {
        i += 1
        var items: [JSONNode] = []
        skipWS()
        if i < b.count, b[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
        while true {
            skipWS()
            guard let v = value(depth: depth + 1) else { return nil }
            items.append(v)
            skipWS()
            guard i < b.count else { return nil }
            if b[i] == UInt8(ascii: ",") { i += 1; continue }
            if b[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
            return nil
        }
    }

    private mutating func string() -> String? {
        let start = i
        i += 1
        while i < b.count {
            if b[i] == UInt8(ascii: "\\") { i += 2; continue }
            if b[i] == UInt8(ascii: "\"") { i += 1; return String(decoding: b[start..<i], as: UTF8.self) }
            i += 1
        }
        return nil
    }

    private mutating func literal(_ word: String, _ kind: JSONNode.ScalarKind) -> JSONNode? {
        let w = Array(word.utf8)
        guard i + w.count <= b.count, Array(b[i..<i + w.count]) == w else { return nil }
        i += w.count
        return .scalar(word, kind)
    }

    private mutating func number() -> JSONNode? {
        let start = i
        while i < b.count, "-+0123456789.eE".utf8.contains(b[i]) { i += 1 }
        guard i > start else { return nil }
        return .scalar(String(decoding: b[start..<i], as: UTF8.self), .number)
    }
}

struct JSONLine: Identifiable {
    enum Kind { case open(String, count: Int, collapsed: Bool, unit: String), close(String), scalar(String, JSONNode.ScalarKind) }
    let id: String
    let depth: Int
    let key: String?
    let kind: Kind
    let comma: Bool
}

enum JSONFlatten {
    static func lines(_ root: JSONNode, collapsed: Set<String>) -> [JSONLine] {
        var out: [JSONLine] = []
        walk(root, path: "$", key: nil, depth: 0, last: true, collapsed: collapsed, into: &out)
        return out
    }

    /// Paths of every non-empty object/array (used for Collapse all).
    static func containerPaths(_ root: JSONNode) -> [String] {
        var paths: [String] = []
        func go(_ n: JSONNode, _ p: String) {
            switch n {
            case .object(let items): if !items.isEmpty { paths.append(p) }; for (i, it) in items.enumerated() { go(it.value, "\(p)/\(i)") }
            case .array(let items): if !items.isEmpty { paths.append(p) }; for (i, it) in items.enumerated() { go(it, "\(p)/\(i)") }
            case .scalar: break
            }
        }
        go(root, "$")
        return paths
    }

    private static func walk(_ n: JSONNode, path: String, key: String?, depth: Int, last: Bool,
                             collapsed: Set<String>, into out: inout [JSONLine]) {
        switch n {
        case .scalar(let raw, let kind):
            out.append(JSONLine(id: path, depth: depth, key: key, kind: .scalar(raw, kind), comma: !last))
        case .object(let items):
            container("{", "}", count: items.count, unit: "key", path: path, key: key, depth: depth, last: last, collapsed: collapsed, into: &out) { buf in
                for (i, it) in items.enumerated() {
                    walk(it.value, path: "\(path)/\(i)", key: it.key, depth: depth + 1, last: i == items.count - 1, collapsed: collapsed, into: &buf)
                }
            }
        case .array(let items):
            container("[", "]", count: items.count, unit: "item", path: path, key: key, depth: depth, last: last, collapsed: collapsed, into: &out) { buf in
                for (i, it) in items.enumerated() {
                    walk(it, path: "\(path)/\(i)", key: nil, depth: depth + 1, last: i == items.count - 1, collapsed: collapsed, into: &buf)
                }
            }
        }
    }

    private static func container(_ open: String, _ close: String, count: Int, unit: String, path: String, key: String?, depth: Int,
                                  last: Bool, collapsed: Set<String>, into out: inout [JSONLine], children: (inout [JSONLine]) -> Void) {
        let isCollapsed = count > 0 && collapsed.contains(path)
        out.append(JSONLine(id: path, depth: depth, key: key, kind: .open(open, count: count, collapsed: isCollapsed, unit: unit),
                            comma: (count == 0 || isCollapsed) ? !last : false))
        guard count > 0, !isCollapsed else { return }
        children(&out)
        out.append(JSONLine(id: path + "/end", depth: depth, key: nil, kind: .close(close), comma: !last))
    }
}

/// Foldable, colourised JSON. Click an arrow to fold one object/array.
struct JSONTreeView: NSViewRepresentable {
    let root: JSONNode
    @Binding var collapsed: Set<String>
    /// Changes when the document changes, so the text is only rebuilt when needed.
    var token: Int = 0

    private static let foldKey = NSAttributedString.Key("proxima.fold")

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let text = JSONTreeTextView(frame: .zero)
        text.isEditable = false; text.isSelectable = true; text.isRichText = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 10, height: 10)
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.usesFindBar = true; text.isIncrementalSearchingEnabled = true
        text.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        text.delegate = context.coordinator
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.hasVerticalScroller = true; scroll.drawsBackground = false; scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.toggle = { id in
            if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
        }
        guard let text = scroll.documentView as? NSTextView else { return }
        guard context.coordinator.token != token || context.coordinator.collapsed != collapsed || text.textStorage?.length == 0 else { return }
        let sameDocument = context.coordinator.token == token
        context.coordinator.token = token; context.coordinator.collapsed = collapsed
        let origin = scroll.contentView.bounds.origin
        text.textStorage?.setAttributedString(Self.render(JSONFlatten.lines(root, collapsed: collapsed)))
        if sameDocument {                         // folding must not move the view
            text.layoutManager?.ensureLayout(for: text.textContainer!)
            scroll.contentView.scroll(to: origin); scroll.reflectScrolledClipView(scroll.contentView)
        } else {
            text.scroll(.zero)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var token = Int.min
        var collapsed: Set<String> = []
        var toggle: (String) -> Void = { _ in }
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let s = link as? String, s.hasPrefix("fold:") else { return false }
            toggle(String(s.dropFirst(5)))
            return true
        }
    }

    /// One attributed string for the whole document, so selection, copy and find work across lines.
    /// Each line starts with a two-character gutter: a fold arrow (a link) or two spaces.
    private static func render(_ lines: [JSONLine]) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let out = NSMutableAttributedString()
        func add(_ s: String, _ color: NSColor, _ extra: [NSAttributedString.Key: Any] = [:]) {
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            attrs.merge(extra) { _, new in new }
            out.append(NSAttributedString(string: s, attributes: attrs))
        }
        let key = NSColor(JSONHighlighter.key), string = NSColor(JSONHighlighter.string)
        let number = NSColor(JSONHighlighter.number), keyword = NSColor(JSONHighlighter.keyword)
        let dim = NSColor.secondaryLabelColor
        for (n, line) in lines.enumerated() {
            add(String(repeating: "  ", count: line.depth), dim)
            if case .open(_, let count, let isCollapsed, _) = line.kind, count > 0 {
                add(isCollapsed ? "▸ " : "▾ ", dim, [.link: "fold:\(line.id)", foldKey: true])
            } else {
                add("  ", dim)
            }
            if let k = line.key { add(k, key); add(": ", dim) }
            switch line.kind {
            case .scalar(let raw, let kind):
                switch kind {
                case .string: add(raw, string)
                case .number: add(raw, number)
                case .bool, .null: add(raw, keyword)
                }
            case .open(let brace, let count, let isCollapsed, let unit):
                let closing = brace == "{" ? "}" : "]"
                if count == 0 { add(brace + closing, dim) }
                else if isCollapsed {
                    add(brace + " … " + closing, dim)
                    add("   \(count) \(unit)\(count == 1 ? "" : "s")", .tertiaryLabelColor)
                } else { add(brace, dim) }
            case .close(let brace): add(brace, dim)
            }
            if line.comma { add(",", dim) }
            if n < lines.count - 1 { add("\n", dim) }
        }
        return out
    }
}

/// Copies without the fold arrows, so what lands on the clipboard is plain JSON text.
final class JSONTreeTextView: NSTextView {
    override func copy(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else { return }
        let text = storage.attributedSubstring(from: range).string
            .replacingOccurrences(of: "▾ ", with: "  ").replacingOccurrences(of: "▸ ", with: "  ")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
