import SwiftUI
import ProximaCore

enum Theme {
    static let accentStart = Color(red: 0.30, green: 0.45, blue: 1.0)
    static let accentEnd = Color(red: 0.66, green: 0.34, blue: 0.97)
    static var accent: LinearGradient {
        LinearGradient(colors: [accentStart, accentEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    static let local = Color(red: 0.13, green: 0.72, blue: 0.68)
    static let delayed = Color.orange

    static func method(_ m: String) -> Color {
        switch m.uppercased() {
        case "GET": return .blue
        case "POST": return .green
        case "PUT": return .orange
        case "DELETE": return .red
        case "PATCH": return .purple
        case "CONNECT": return .gray
        default: return .secondary
        }
    }

    static func status(_ code: Int?) -> Color {
        guard let code else { return .secondary }
        switch code {
        case 200..<300: return .green
        case 300..<400: return .blue
        case 400..<500: return .orange
        case 500..<600: return .red
        default: return .secondary
        }
    }
}

struct MethodBadge: View {
    let method: String
    var body: some View {
        Text(method.uppercased())
            .font(.system(size: 10.5, weight: .bold, design: .rounded))
            .foregroundStyle(Theme.method(method))
            .frame(minWidth: 50)
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
            .background(Theme.method(method).opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

struct StatusPill: View {
    let flow: Flow
    var body: some View {
        let color = flow.state == .failed ? Color.red : Theme.status(flow.statusCode)
        Group {
            switch flow.state {
            case .pending:
                ProgressView().controlSize(.mini)
            case .failed:
                Text("ERR")
            case .completed:
                Text(flow.statusCode.map(String.init) ?? "—")
            }
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
        .foregroundStyle(color)
        .frame(minWidth: 36)
        .padding(.vertical, 2)
        .padding(.horizontal, 5)
        .background(color.opacity(0.14), in: Capsule())
    }
}

struct TagBadge: View {
    let text: String
    let icon: String
    let color: Color
    var body: some View {
        Label(text, systemImage: icon)
            .font(.system(size: 10, weight: .semibold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(color)
            .padding(.vertical, 2)
            .padding(.horizontal, 6)
            .background(color.opacity(0.14), in: Capsule())
    }
}

struct Card<Content: View>: View {
    var title: String?
    var icon: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 8) {
                    if let icon {
                        Image(systemName: icon).foregroundStyle(Theme.accent)
                    }
                    Text(title).font(.headline)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}

enum Fmt {
    static func bytes(_ n: Int) -> String {
        n == 0 ? "—" : ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
    static func duration(_ t: TimeInterval?) -> String {
        guard let t else { return "—" }
        return t < 1 ? String(format: "%.0f ms", t * 1000) : String(format: "%.2f s", t)
    }
    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}
