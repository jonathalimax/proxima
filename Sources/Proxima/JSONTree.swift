import SwiftUI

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
struct JSONTreeView: View {
    let root: JSONNode
    @Binding var collapsed: Set<String>

    var body: some View {
        let lines = JSONFlatten.lines(root, collapsed: collapsed)
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in row(line) }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ line: JSONLine) -> some View {
        var foldable = false, isCollapsed = false
        if case .open(_, let count, let c, _) = line.kind, count > 0 { foldable = true; isCollapsed = c }
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Color.clear.frame(width: CGFloat(line.depth) * 16, height: 1)
            if foldable {
                Button {
                    if isCollapsed { collapsed.remove(line.id) } else { collapsed.insert(line.id) }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 14, height: 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isCollapsed ? "Expand" : "Collapse")
            } else {
                Color.clear.frame(width: 14, height: 1)
            }
            Text(attributed(line))
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
    }

    private func attributed(_ line: JSONLine) -> AttributedString {
        var out = AttributedString()
        func add(_ s: String, _ color: Color) { var a = AttributedString(s); a.foregroundColor = color; out.append(a) }
        if let k = line.key { add(k, JSONHighlighter.key); add(": ", .secondary) }
        switch line.kind {
        case .scalar(let raw, let kind):
            switch kind {
            case .string: add(raw, JSONHighlighter.string)
            case .number: add(raw, JSONHighlighter.number)
            case .bool, .null: add(raw, JSONHighlighter.keyword)
            }
        case .open(let brace, let count, let collapsed, let unit):
            let closing = brace == "{" ? "}" : "]"
            if count == 0 { add(brace + closing, .secondary) }
            else if collapsed {
                add(brace, .secondary); add(" … ", .secondary); add(closing, .secondary)
                add("   \(count) \(unit)\(count == 1 ? "" : "s")", Color.secondary.opacity(0.7))
            } else { add(brace, .secondary) }
        case .close(let brace): add(brace, .secondary)
        }
        if line.comma { add(",", .secondary) }
        return out
    }
}
