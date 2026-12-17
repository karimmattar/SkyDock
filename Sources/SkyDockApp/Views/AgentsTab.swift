import AppKit
import SwiftUI
import SkyDockKit

/// Live status of AI coding agents (Claude Code, Codex, Gemini CLI, Cursor…) fed by hooks,
/// with their token usage and plan limits read from local logs.
struct AgentsTab: View {
    @ObservedObject var agents: AgentService
    @ObservedObject var usage: UsageService

    var body: some View {
        HStack(spacing: 12) {
            sessionsCard.frame(maxWidth: .infinity)
            AgentSidePanel(agents: agents, usage: usage).frame(width: 218)
        }
        .onAppear {
            agents.subscribe()
            agents.refreshInstallState()
            usage.subscribe()
        }
        .onDisappear {
            agents.unsubscribe()
            usage.unsubscribe()
        }
    }

    private var sessionsCard: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(title: "Sessions", symbol: "sparkles", trailing: AnyView(
                    Group {
                        if agents.sessions.contains(where: { $0.state == .done || $0.state == .ended || $0.state == .error }) {
                            Button("Clear finished") { agents.clearFinished() }
                                .buttonStyle(.plain)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.islandTertiary)
                        }
                    }
                ))
                if agents.sessions.isEmpty {
                    if agents.detected.isEmpty {
                        EmptyStateView(symbol: "sparkles",
                                       title: "No agent sessions yet",
                                       message: "Install the hooks on the right, then start Claude Code, Codex or Gemini CLI. SkyDock shows when they're working, need you, or finish.")
                    } else {
                        detectedList
                    }
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            ForEach(agents.sessions) { session in
                                AgentSessionRow(session: session, agents: agents)
                            }
                        }
                    }
                    .scrollBounceDisabled()
                }
            }
        }
    }

    private var detectedList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Running now (no hooks yet — install them for live status):")
                .font(.caption)
                .foregroundStyle(Color.islandTertiary)
            ForEach(agents.detected) { process in
                HStack(spacing: 8) {
                    AgentIcon(kind: process.agent, size: 18)
                    Text(process.agent.displayName).font(.callout.weight(.semibold)).foregroundStyle(Color.islandPrimary)
                    if let cwd = process.cwd {
                        Text((cwd as NSString).lastPathComponent).font(.subheadline).foregroundStyle(Color.islandSecondary)
                    }
                    Spacer()
                    Text(verbatim: "pid \(process.pid)").font(.system(.caption, design: .monospaced)).foregroundStyle(Color.islandTertiary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct AgentSessionRow: View {
    let session: AgentSession
    let agents: AgentService
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // The app's own icon stands on its own; a symbol sits on a soft circle of its color.
            if session.agent.appIcon != nil {
                AgentIcon(kind: session.agent, size: 30)
            } else {
                ZStack {
                    Circle().fill(session.agent.tint.opacity(0.16)).frame(width: 30, height: 30)
                    AgentIcon(kind: session.agent, size: 22)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.project)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.islandPrimary)
                        .lineLimit(1)
                    StatePill(state: session.state)
                }
                // What an agent waiting on you needs is the line that matters: give it room.
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Color.islandSecondary)
                    .lineLimit(session.state == .waiting || session.state == .error ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if hovering {
                HStack(spacing: 0) {
                    // Sessions without a folder (from a link, or an agent that didn't say) have nothing to open.
                    if session.cwd?.isEmpty == false {
                        IconButton(symbol: "folder", size: 11, help: "Show folder") { agents.openFolder(session) }
                        IconButton(symbol: "chevron.left.forwardslash.chevron.right", size: 11, help: "Open in editor") { agents.openInEditor(session) }
                    }
                    IconButton(symbol: "xmark", size: 10, tint: .islandTertiary, help: "Dismiss") { agents.dismiss(session) }
                }
            } else {
                Text(session.stateChanged, style: .relative)
                    .font(.system(.caption, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.islandTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: 70, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(session.state.needsAttention ? Color.warning.opacity(0.1) : (hovering ? Color.white.opacity(0.06) : Color.white.opacity(0.03)))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { agents.openInEditor(session) }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts: [String] = [session.agent.displayName]
        switch session.state {
        case .working:
            if let tool = session.tool { parts.append(tool) } else if let message = session.message { parts.append(message) }
        case .waiting, .error, .done:
            if let message = session.message, !message.isEmpty { parts.append(message) }
        default:
            break
        }
        return parts.joined(separator: " · ")
    }
}

struct StatePill: View {
    let state: AgentState

    var body: some View {
        HStack(spacing: 4) {
            switch state {
            case .working:
                SpinnerView(color: NSColor(DockTab.agents.tint)).frame(width: 8, height: 8)
            case .waiting:
                PulsingDot(color: .warning).frame(width: 6, height: 6)
            default:
                Circle().fill(color).frame(width: 6, height: 6)
            }
            Text(title).font(.caption.weight(.bold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    private var title: String {
        switch state {
        case .idle: return "Ready"
        case .working: return "Working"
        case .waiting: return "Needs you"
        case .done: return "Done"
        case .error: return "Error"
        case .ended: return "Ended"
        }
    }

    private var color: Color {
        switch state {
        case .idle: return .islandSecondary
        case .working: return DockTab.agents.tint
        case .waiting: return .warning
        case .done: return .success
        case .error: return .failure
        case .ended: return .islandTertiary
        }
    }
}

/// The right-hand card: usage and limits, or hook installation.
struct AgentSidePanel: View {
    @ObservedObject var agents: AgentService
    @ObservedObject var usage: UsageService
    @EnvironmentObject var settings: SettingsStore
    @State private var page: Page?

    enum Page: String, CaseIterable {
        case usage = "Usage", hooks = "Hooks"
    }

    /// Usage first once any hook is installed; until then, hooks are the next step.
    private var shown: Page {
        guard settings.prefs.agentUsageEnabled else { return .hooks }
        if let page { return page }
        return agents.installed.values.contains(true) || usage.report?.isEmpty == false ? .usage : .hooks
    }

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                if settings.prefs.agentUsageEnabled {
                    PageSwitcher(pages: Page.allCases.map(\.rawValue), selection: Binding(
                        get: { shown.rawValue }, set: { page = Page(rawValue: $0) }))
                } else {
                    SectionLabel(title: "Hooks", symbol: "link")
                }
                switch shown {
                case .usage: UsageSummary(usage: usage)
                case .hooks: HooksList(agents: agents)
                }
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

/// One-click hook installation for the supported CLIs.
struct HooksList: View {
    @ObservedObject var agents: AgentService
    @EnvironmentObject var settings: SettingsStore
    @State private var busy: AgentKind?
    @State private var message: String?

    private static let supported: [AgentKind] = [.claude, .codex, .gemini]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Self.supported, id: \.self) { agent in
                HStack(spacing: 8) {
                    AgentIcon(kind: agent, size: 16)
                    Text(agent.displayName).font(.subheadline.weight(.medium)).foregroundStyle(Color.islandPrimary).lineLimit(1)
                    Spacer(minLength: 0)
                    if busy == agent {
                        SpinnerView(color: .white).frame(width: 12, height: 12)
                    } else {
                        Toggle(agent.displayName, isOn: Binding(get: { agents.installed[agent] ?? false }, set: { set(agent, $0) }))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .labelsHidden()
                            .tint(DockTab.agents.tint)
                            .help((agents.installed[agent] ?? false) ? "Remove SkyDock hooks" : "Install SkyDock hooks")
                    }
                }
            }
            Spacer(minLength: 0)
            // The built-in hint is Markdown (the command in code style); messages are shown as is.
            Group {
                if let message {
                    Text(verbatim: message)
                } else {
                    Text("Cursor & others: run `skydock agent-hook <name>` from their hook settings.")
                }
            }
            .font(.caption)
            .foregroundStyle(message == nil ? Color.islandTertiary : Color.islandSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func set(_ agent: AgentKind, _ install: Bool) {
        busy = agent
        agents.setHooks(agent, installed: install) { success, text in
            busy = nil
            message = success ? text : "⚠️ " + text
        }
    }
}
