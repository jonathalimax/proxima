import SwiftUI
import Charts
import ProximaCore

struct InsightsView: View {
    @Environment(AppModel.self) private var model
    @State private var coach = TipCoach()

    private struct Point: Identifiable {
        let id = UUID(); let day: Date; let kind: String; let count: Int
    }

    private var points: [Point] {
        model.stats.lastDays(7).flatMap { d in
            [Point(day: d.date, kind: "Map Local", count: d.stats.mapLocal),
             Point(day: d.date, kind: "Slowed", count: d.stats.delayed),
             Point(day: d.date, kind: "Errors spotted", count: d.stats.errors)]
        }
    }

    var body: some View {
        let s = model.stats
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero(s)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
                    StatCard(title: "Map Local responses", value: "\(s.mapLocalServed)", caption: "answered from your own JSON or files",
                             icon: "doc.on.doc.fill", color: Theme.local)
                    StatCard(title: "Slow requests simulated", value: "\(s.delayedRequests)", caption: waitText(s.delaySecondsInjected),
                             icon: "tortoise.fill", color: Theme.delayed)
                    StatCard(title: "Errors spotted", value: "\(s.errorsCaught)", caption: "failed or 4xx/5xx responses you could inspect",
                             icon: "exclamationmark.triangle.fill", color: .red)
                    StatCard(title: "Requests inspected", value: "\(s.totalRequests)", caption: "\(s.rulesCreated) rules · \(s.domainsProxied) domains proxied",
                             icon: "waveform.path.ecg", color: .blue)
                }
                chart
                tipCard
                Text("Using Proxima since \(s.firstUse.formatted(date: .abbreviated, time: .omitted)) · stats stay on this Mac.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Insights")
        .task { if coach.tip.isEmpty { await coach.nextTip(stats: model.stats) } }
    }

    private func hero(_ s: UsageStats) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(s.assists)")
                .font(.system(size: 54, weight: .bold, design: .rounded))
                .foregroundStyle(LinearGradient(colors: [.purple, .blue], startPoint: .leading, endPoint: .trailing))
            VStack(alignment: .leading, spacing: 2) {
                Text("times Proxima helped you debug").font(.title3.weight(.semibold))
                Text("Today: \(s.today.requests) requests · \(s.today.mapLocal) mocked · \(s.today.delayed) slowed · \(s.today.errors) errors")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Last 7 days", systemImage: "chart.bar.fill").font(.headline)
            Chart(points) { p in
                BarMark(x: .value("Day", p.day, unit: .day), y: .value("Times", p.count))
                    .foregroundStyle(by: .value("Kind", p.kind))
                    .cornerRadius(3)
            }
            .chartForegroundStyleScale(["Map Local": Theme.local, "Slowed": Theme.delayed, "Errors spotted": Color.red])
            .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.abbreviated)) } }
            .frame(height: 170)
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private var tipCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(coach.source == .appleIntelligence ? "Tip from Apple Intelligence" : "Tip", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(LinearGradient(colors: [.pink, .orange, .purple], startPoint: .leading, endPoint: .trailing))
                Spacer()
                Button {
                    Task {
                        await coach.nextTip(stats: model.stats)
                        model.bumpStats { $0.tipsRead += 1 }
                    }
                } label: {
                    if coach.isLoading { ProgressView().controlSize(.small) } else { Label("New tip", systemImage: "arrow.clockwise") }
                }
                .disabled(coach.isLoading)
            }
            Text(coach.tip.isEmpty ? "Thinking…" : coach.tip)
                .font(.body).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if coach.source == .appleIntelligence {
                Text("Written on-device by Apple Intelligence from your usage numbers — nothing is sent anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let note = coach.unavailableNote {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(LinearGradient(colors: [.purple.opacity(0.16), .blue.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func waitText(_ seconds: Double) -> String {
        if seconds < 1 { return "test loading and timeout states" }
        let m = Int(seconds / 60)
        return m >= 1 ? "≈ \(m) min of slow network simulated" : "≈ \(Int(seconds)) s of slow network simulated"
    }
}

private struct StatCard: View {
    let title: String, value: String, caption: String, icon: String, color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon).foregroundStyle(color)
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }
            Text(value).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}
