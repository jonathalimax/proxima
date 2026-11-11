import Foundation
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Short, personalised tips about Proxima and about using AI to debug faster.
/// Uses Apple Intelligence (on-device) when available, otherwise a built-in tip list.
@MainActor
@Observable
final class TipCoach {
    enum Source { case appleIntelligence, builtIn }

    var tip = ""
    var source: Source = .builtIn
    var isLoading = false
    /// Why Apple Intelligence isn't being used (nil when it is, or before the first tip).
    var unavailableNote: String?

    @ObservationIgnored private var recent: [String] = []
    @ObservationIgnored private var builtInIndex = Int.random(in: 0..<100)

    static let builtInTips: [String] = [
        "Right-click any captured request and choose “Map Local from this response” — you get an editable copy of the real answer to tweak into an error or empty state.",
        "Add a delay to just one endpoint (right-click a domain → Delay this domain) to see loading and timeout states without slowing your whole app.",
        "Use the Slow 3G or Very Bad Network presets, then watch the Duration column to spot calls that block your UI.",
        "Open Discovered to see every other domain your app talks to — one click on Proxy starts capturing it.",
        "Filter by the API chip to hide images, scripts and fonts and keep only the backend calls.",
        "Connect Claude to Proxima’s MCP server (claude mcp add --transport http proxima http://127.0.0.1:8898/mcp) and ask it: “find the failing requests and map a 500 for /checkout”.",
        "Ask an AI assistant to write the Map Local JSON for you: paste the real response, say what edge case you need (empty list, expired token, long text), then Format JSON.",
        "Pin a rule to one app with the App field (e.g. Rosie) so a Map Local or delay only affects that simulator app, not your browser.",
        "Group rules by domain in Map Local and switch them off with the toggle instead of deleting them — handy for A/B-ing a bug.",
        "Running a physical device? Join the same Wi-Fi, set its HTTP proxy to your Mac’s IP and the Proxima port, then install the certificate from the Setup screen.",
    ]

    private static let instructions = """
    You are the friendly built-in coach of Proxima, a macOS HTTP(S) debugging proxy for developers (like Proxyman). \
    Proxima features: Proxied Domains (only listed domains are decrypted and recorded); Map Local (answer matching requests with \
    inline JSON or a file instead of the server); Delay & Throttle (per domain, per app or per endpoint, plus presets such as Slow 3G) \
    to test slow networks; a Discovered list of other domains with one-click Proxy; filters by app, simulator/device, domain and \
    request type (API, HTML, JS, CSS, Images); Format JSON in the Map Local editor; right-click a request → Map Local from this response; \
    and a local MCP server so AI assistants such as Claude can read captured traffic and create rules. \
    Reply with exactly ONE practical tip, at most two short sentences, plain text without markdown or emoji, no greeting. \
    Mix tips about getting more from Proxima with tips about using AI assistants to debug and test faster. \
    When the usage numbers show something relevant, personalise the tip to them. Never invent features that are not listed.
    """

    func nextTip(stats: UsageStats) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                do {
                    let session = LanguageModelSession(instructions: Self.instructions)
                    var prompt = "My usage so far: \(stats.summaryForPrompt)\nGive me one new tip."
                    if !recent.isEmpty { prompt += " Do not repeat these: " + recent.suffix(3).joined(separator: " | ") }
                    let reply = try await session.respond(to: prompt)
                    let text = reply.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        tip = text; source = .appleIntelligence; unavailableNote = nil
                        recent.append(text)
                        return
                    }
                } catch {
                    unavailableNote = "Apple Intelligence couldn’t answer just now (\(error.localizedDescription))."
                }
            case .unavailable(let reason):
                let r = String(describing: reason)
                if r.localizedCaseInsensitiveContains("NotEnabled") {
                    unavailableNote = "Turn on Apple Intelligence in System Settings for personalised tips."
                } else if r.localizedCaseInsensitiveContains("NotReady") {
                    unavailableNote = "Apple Intelligence is still downloading its model — personalised tips will appear soon."
                } else if r.localizedCaseInsensitiveContains("NotEligible") {
                    unavailableNote = "This Mac doesn’t support Apple Intelligence, so Proxima shows built-in tips."
                } else {
                    unavailableNote = "Apple Intelligence isn’t available right now."
                }
            @unknown default:
                unavailableNote = "Apple Intelligence isn’t available right now."
            }
        } else {
            unavailableNote = "Personalised tips need macOS 26 with Apple Intelligence."
        }
        #else
        unavailableNote = "Personalised tips need macOS 26 with Apple Intelligence."
        #endif

        builtInIndex += 1
        tip = Self.builtInTips[builtInIndex % Self.builtInTips.count]
        source = .builtIn
    }
}
