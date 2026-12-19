import SwiftUI
import SkyDockKit

// Settings → AI → Gateway → Usage: requests, tokens, cost and speed over the last 24 hours, 7
// days or 30 days, for everything that went through the gateway (apps, chats with a model,
// Quick Ask, and agents signed in with the gateway). Built from the metadata-only log.

struct GatewayUsageGroup: View {
    @ObservedObject var hub: AgentHub
    @EnvironmentObject var settings: SettingsStore
    let providers: [GatewayProviderInfo]
    @AppStorage("gateway.usageWindow") private var windowID = GatewayUsageWindow.day.rawValue
    @State private var report: GatewayUsageReport?

    private var window: GatewayUsageWindow { GatewayUsageWindow(rawValue: windowID) ?? .day }

    var body: some View {
        SettingsGroup(title: "Usage", footer: footer) {
            Picker("Period", selection: $windowID) {
                ForEach(GatewayUsageWindow.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if let report, report.window == window, report.total.requests > 0 {
                tiles(report)
                GatewayUsageBars(report: report)
                    .frame(height: 72)
                    .padding(.vertical, 2)
                ForEach(report.providers) { provider in providerRow(provider) }
            } else {
                Text(report == nil ? "Loading…" : "No requests in the last \(window.title.lowercased()).")
                    .foregroundStyle(.secondary)
            }
            ToggleRow(title: "Show usage in the menu bar",
                      subtitle: "The last 24 hours' cost (or requests) next to SkyDock's menu bar icon.",
                      isOn: $settings.prefs.gatewayUsageInMenuBar)
        }
        .onAppear(perform: load)
        .onChange(of: windowID) { _ in load() }
        .onChange(of: hub.gatewayActivity) { _ in load() }
        .onChange(of: hub.isConnected) { _ in load() }
    }

    private var footer: String? {
        guard let report, report.total.requests > 0 else { return nil }
        var notes = ["Costs count models with a price set in their provider's settings."]
        if report.total.estimated { notes.append("~ marks counts SkyDock estimated.") }
        if report.truncated { notes.append("Only the newest requests were counted.") }
        return notes.joined(separator: " ")
    }

    // MARK: Pieces

    private func tiles(_ report: GatewayUsageReport) -> some View {
        let total = report.total
        return HStack(alignment: .top, spacing: DS.Space.m) {
            tile("Requests", "\(total.requests)", detail: total.failures > 0 ? "\(total.failures) failed" : "all answered")
            tile("Tokens", GatewayUsageReport.compact(total.tokens) + (total.estimated ? "~" : ""),
                 detail: "\(GatewayUsageReport.compact(total.inputTokens)) in · \(GatewayUsageReport.compact(total.outputTokens)) out")
            tile("Cost", GatewayUsageReport.money(total.cost) ?? "—", detail: total.cost > 0 ? "USD" : "no prices")
            tile("Speed", total.tokensPerSecond.map { String(format: "%.0f", $0) } ?? "—",
                 detail: total.tokensPerSecond == nil ? "no answers" : "tokens a second")
        }
        .padding(.vertical, 2)
    }

    private func tile(_ title: String, _ value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func providerRow(_ provider: GatewayUsageReport.Provider) -> some View {
        let info = providers.first { $0.id == provider.id }
        let models = provider.models.map { "\($0.model) (\($0.stats.requests))" }.joined(separator: ", ")
        return HStack(spacing: 10) {
            if provider.id.isEmpty {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
            } else {
                GatewayProviderMark(preset: info?.preset ?? "", isLocal: info?.isLocal ?? false)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.id.isEmpty ? "Not answered" : (info?.name ?? provider.id))
                Text(GatewayUsageReport.line(provider.stats)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let speed = GatewayUsageReport.speed(provider.stats) {
                Text(speed).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .help(provider.id.isEmpty ? "Requests no provider could answer (all busy, at a limit, or without a key)" : models)
        .accessibilityElement(children: .combine)
    }

    private func load() {
        guard settings.prefs.agentHubEnabled, hub.isConnected else { return }
        let wanted = window
        hub.call(DaemonMethod.gatewayUsage, ["window": .string(wanted.rawValue)]) { result in
            guard case let .success(value) = result, wanted == window,
                  let decoded = try? value["report"]?.decode(GatewayUsageReport.self) else { return }
            report = decoded
        }
    }
}

/// Requests per hour (24 hours) or per day: one bar each, in SkyDock's sky blue, with the
/// part that failed in the warning color on top. Hover a bar for its numbers.
struct GatewayUsageBars: View {
    let report: GatewayUsageReport

    private var peak: Int { max(1, report.buckets.map(\.requests).max() ?? 1) }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                let count = max(1, report.buckets.count)
                let gap: CGFloat = 2
                let width = max(1, (proxy.size.width - gap * CGFloat(count - 1)) / CGFloat(count))
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(Array(report.buckets.enumerated()), id: \.offset) { _, bucket in
                        bar(bucket, width: width, height: proxy.size.height)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                }
            }
            HStack {
                Text(label(report.buckets.first?.start))
                Spacer()
                Text(report.window.bucketsAreHours ? "Now" : "Today")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Requests over the last \(report.window.title.lowercased())")
        .accessibilityValue(accessibilitySummary)
    }

    private func bar(_ bucket: GatewayUsageReport.Bucket, width: CGFloat, height: CGFloat) -> some View {
        let total = CGFloat(bucket.requests) / CGFloat(peak) * height
        let failed = CGFloat(bucket.failures) / CGFloat(peak) * height
        let both = bucket.failures > 0 && bucket.requests > bucket.failures
        return VStack(spacing: both ? 2 : 0) {
            if bucket.failures > 0 {
                Rectangle().fill(Color.warning).frame(height: max(2, failed - (both ? 1 : 0)))
            }
            if bucket.requests > bucket.failures {
                Rectangle().fill(Color.brandSky).frame(height: max(2, total - failed - (both ? 1 : 0)))
            }
        }
        .clipShape(TopRoundedBar(radius: min(4, width / 2)))
        .frame(width: width, height: bucket.requests == 0 ? 0 : max(2, total), alignment: .bottom)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .contentShape(Rectangle())
        .help(tooltip(bucket))
    }

    private func label(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(report.window.bucketsAreHours ? "j" : "MMMd")
        return formatter.string(from: date)
    }

    private func tooltip(_ bucket: GatewayUsageReport.Bucket) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(report.window.bucketsAreHours ? "MMMd j:mm" : "EEE MMMd")
        var parts = ["\(bucket.requests) request\(bucket.requests == 1 ? "" : "s")"]
        if bucket.failures > 0 { parts.append("\(bucket.failures) failed") }
        if bucket.tokens > 0 { parts.append("\(GatewayUsageReport.compact(bucket.tokens)) tokens") }
        if let cost = GatewayUsageReport.money(bucket.cost) { parts.append(cost) }
        return formatter.string(from: bucket.start) + ": " + parts.joined(separator: " · ")
    }

    private var accessibilitySummary: String {
        let busiest = report.buckets.max { $0.requests < $1.requests }
        var text = GatewayUsageReport.line(report.total)
        if let busiest, busiest.requests > 0 { text += ". Busiest: " + tooltip(busiest) }
        return text
    }
}

/// A bar with its top corners rounded and its foot square on the baseline.
private struct TopRoundedBar: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.width / 2, rect.height)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r,
                    startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r,
                    startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
