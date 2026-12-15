import AppKit
import SwiftUI
import SkyDockKit

/// The Agents tab: the Agent Hub's chats and automations, and the agents' token usage and plan
/// limits read from local logs.
struct AgentsTab: View {
    @ObservedObject var usage: UsageService
    @ObservedObject var hub: AgentHub
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        HStack(spacing: 12) {
            AgentHubCard(hub: hub).frame(maxWidth: .infinity)
            if settings.prefs.agentUsageEnabled {
                AgentSidePanel(usage: usage).frame(width: 218)
            }
        }
        .onAppear { usage.subscribe() }
        .onDisappear { usage.unsubscribe() }
    }
}

/// The right-hand card: the agents' usage and plan limits.
struct AgentSidePanel: View {
    @ObservedObject var usage: UsageService

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                SectionLabel(title: "Usage", symbol: "chart.bar")
                UsageSummary(usage: usage)
            }
        }
    }
}

/// A compact two- or three-way switch for the island's dark cards.
struct PageSwitcher: View {
    let pages: [String]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(pages, id: \.self) { page in
                let selected = page == selection
                Button { withAnimation(DS.Motion.selection) { selection = page } } label: {
                    Text(page)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(selected ? Color.islandPrimary : Color.islandTertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(selected ? Color.islandCardHover : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.islandFill))
    }
}

/// Today's tokens and estimated API value, the week at a glance, and plan-limit windows.
struct UsageSummary: View {
    @ObservedObject var usage: UsageService

    var body: some View {
        if let report = usage.report, !report.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                header(report)
                WeekBars(days: report.days, color: DockTab.agents.tint)
                    .frame(height: 24)
                    .help("Last 7 days · \(Format.tokens(report.period.tokens.total)) tokens · \(Format.usd(report.period.cost)) API value")
                Spacer(minLength: 0)
                limits(report)
            }
        } else if usage.report == nil {
            VStack(spacing: 6) {
                SpinnerView(color: .white).frame(width: 14, height: 14)
                Text("Reading local logs…").font(.caption).foregroundStyle(Color.islandTertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("No usage this week").font(.callout.weight(.semibold)).foregroundStyle(Color.islandSecondary)
                Text("Tokens, API value and plan limits appear here once you use Claude Code or Codex.")
                    .font(.caption).foregroundStyle(Color.islandTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func header(_ report: UsageReport) -> some View {
        let today = report.today?.total ?? UsageTotals()
        return VStack(alignment: .leading, spacing: 1) {
            Text("Today").font(.caption.weight(.semibold)).foregroundStyle(Color.islandTertiary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.usd(today.cost))
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.islandPrimary)
                Text("\(Format.tokens(today.tokens.total)) tokens")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Color.islandSecondary)
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .combine)
        .help("Estimated value at API list prices. Subscriptions are billed differently.")
    }

    @ViewBuilder
    private func limits(_ report: UsageReport) -> some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 5) {
            if let window = report.claudeWindow {
                LimitRow(agent: .claude, title: "5-hour window",
                         value: "\(Format.tokens(window.totals.tokens.total))",
                         fraction: now.timeIntervalSince(window.start) / window.end.timeIntervalSince(window.start),
                         resets: window.end, color: .claude)
                    .help("Estimated from the log: Claude's usage limits run in 5-hour windows that start with your first message.")
            }
            if let limits = report.codexLimits {
                ForEach(limits.current(now: now), id: \.title) { window in
                    LimitRow(agent: .codex, title: window.title, value: "\(Int(window.usedPercent.rounded()))%",
                             fraction: window.usedPercent / 100, resets: window.resetsAt,
                             color: window.usedPercent >= UsageService.warningPercent ? .warning : AgentKind.codex.tint)
                        .help("As last reported by Codex.")
                }
            }
        }
    }
}

/// Seven small bars, today highlighted.
struct WeekBars: View {
    let days: [UsageReport.Day]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let top = max(days.map { Double($0.total.tokens.total) }.max() ?? 1, 1)
            let gap: CGFloat = 3
            let width = max(2, (geo.size.width - gap * CGFloat(max(days.count - 1, 0))) / CGFloat(max(days.count, 1)))
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                    let value = Double(day.total.tokens.total) / top
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(index == days.count - 1 ? color : color.opacity(0.35))
                        .frame(width: width, height: max(2, geo.size.height * CGFloat(value)))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .accessibilityHidden(true)
    }
}

struct LimitRow: View {
    let agent: AgentKind
    let title: String
    let value: String
    let fraction: Double
    let resets: Date?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                AgentIcon(kind: agent, size: 12)
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(Color.islandSecondary).lineLimit(1)
                Text(value).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Color.islandPrimary)
                Spacer(minLength: 2)
                if let resets {
                    Text(UsageService.resetText(resets))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Color.islandTertiary)
                        .lineLimit(1)
                }
            }
            LevelBar(value: fraction, color: color).frame(height: 3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(agent.displayName) \(title), \(value)" + (resets.map { ", resets \(UsageService.resetText($0))" } ?? ""))
    }
}
