import SwiftUI
import AppKit

/// Editable, syntax-coloured JSON text view.
struct JSONEditor: NSViewRepresentable {
    enum Language { case json, headers }
    @Binding var text: String
    var language: Language = .json

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.usesFindBar = true; tv.isIncrementalSearchingEnabled = true
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 6, height: 8)
        tv.font = Self.font
        tv.delegate = context.coordinator
        tv.string = text
        Self.highlight(tv, language)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView, tv.string != text else { return }
        let sel = tv.selectedRange()
        tv.string = text
        Self.highlight(tv, language)
        tv.setSelectedRange(NSRange(location: min(sel.location, (text as NSString).length), length: 0))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: JSONEditor
        init(_ p: JSONEditor) { parent = p }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
            JSONEditor.highlight(tv, parent.language)
        }
    }

    // MARK: highlighting

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    private static let rules: [(NSRegularExpression, NSColor)] = {
        func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
        return [
            (re(#"[{}\[\],:]"#), .secondaryLabelColor),
            (re(#"-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#), .systemOrange),
            (re(#"\b(?:true|false|null)\b"#), .systemPink),
            (re(#""(?:[^"\\\n]|\\.)*""#), .systemGreen),
            (re(#""(?:[^"\\\n]|\\.)*"(?=\s*:)"#), .systemTeal),   // keys override string colour
        ]
    }()

    /// "Name: value" lines: names teal, the colon dim, values green.
    private static let headerLine = try! NSRegularExpression(pattern: #"^([^:\n]+)(:)(.*)$"#, options: .anchorsMatchLines)

    static func highlight(_ tv: NSTextView, _ language: Language = .json) {
        guard let storage = tv.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: full)
        storage.addAttribute(.font, value: font, range: full)
        if language == .headers {
            headerLine.enumerateMatches(in: storage.string, range: full) { m, _, _ in
                guard let m else { return }
                storage.addAttribute(.foregroundColor, value: NSColor.systemTeal, range: m.range(at: 1))
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: m.range(at: 2))
                storage.addAttribute(.foregroundColor, value: NSColor.systemGreen, range: m.range(at: 3))
            }
            storage.endEditing()
            return
        }
        for (regex, color) in rules {
            regex.enumerateMatches(in: storage.string, range: full) { m, _, _ in
                if let r = m?.range { storage.addAttribute(.foregroundColor, value: color, range: r) }
            }
        }
        storage.endEditing()
    }
}

enum JSONTools {
    /// nil = valid; otherwise a short reason.
    static func validate(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "Empty" }
        do { _ = try JSONSerialization.jsonObject(with: Data(t.utf8), options: [.fragmentsAllowed]); return nil }
        catch {
            let d = (error as NSError).userInfo["NSDebugDescription"] as? String
            return d ?? "Invalid JSON"
        }
    }

    static func format(_ text: String, minify: Bool = false) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]),
              let out = try? JSONSerialization.data(withJSONObject: obj,
                  options: (minify ? [] : [.prettyPrinted]) + [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]),
              let s = String(data: out, encoding: .utf8) else { return nil }
        return s
    }
}

private func + (a: JSONSerialization.WritingOptions, b: JSONSerialization.WritingOptions) -> JSONSerialization.WritingOptions { a.union(b) }
