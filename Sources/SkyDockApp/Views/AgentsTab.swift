import AppKit
import SwiftUI
import SkyDockKit

/// The Agents tab: the Agent Hub's chats and automations, coding agents running in a terminal
/// (when their hooks are on in Settings → AI → Agents → Terminal), and the agents' token usage and plan
/// limits read from local logs.
struct AgentsTab: View {
    @ObservedObject var agents: AgentService
    @ObservedObject var usage: UsageService
    @ObservedObject var hub: AgentHub
    /// Opens Settings → AI → Agents → Terminal, where terminal sessions are turned on.
    var openAgentSettings: () -> Void = {}
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        HStack(spacing: DS.Space.m) {
            AgentHubCard(hub: hub, agents: agents, openAgentSettings: openAgentSettings).frame(maxWidth: .infinity)
            if settings.prefs.agentUsageEnabled {
                AgentSidePanel(usage: usage).frame(width: 218)
            }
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
}

// MARK: - Terminal sessions

/// Coding agents running in a terminal, as their hooks report them. Read-only here: the hooks
/// are turned on and off in Settings → AI → Agents → Terminal.
struct TerminalSessionsPage: View {
    @ObservedObject var agents: AgentService
    var openAgentSettings: () -> Void

    private var hooksOn: Bool { agents.installed.values.contains(true) }

    var body: some View {
        if !agents.sessions.isEmpty {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(agents.sessions) { session in TerminalSessionRow(session: session, agents: agents) }
                }
            }
            .scrollBounceDisabled()
            .scrollEdgeFade()
        } else if !agents.detected.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(hooksOn ? "Running now. Each shows here once it reports in (restart it if it started before its hook was on)."
                             : "Running now. To see when they're working or need you, turn them on in Settings → AI → Agents → Terminal.")
                    .font(.caption)
                    .foregroundStyle(Color.islandTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(agents.detected) { process in
                    HStack(spacing: DS.Space.s) {
                        AgentIcon(kind: process.agent, size: 16)
                        Text(process.agent.displayName).font(.callout.weight(.medium)).foregroundStyle(Color.islandPrimary)
                        if let cwd = process.cwd {
                            Text((cwd as NSString).lastPathComponent).font(.caption).foregroundStyle(Color.islandSecondary).lineLimit(1)
                        }
                        Spacer(minLength: DS.Space.xs)
                        Text(verbatim: "pid \(process.pid)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(Color.islandTertiary)
                    }
                    .padding(.horizontal, 6)
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
                if !hooksOn {
                    PillButton(title: "Open Settings", symbol: "gearshape", action: openAgentSettings)
                }
            }
        } else if hooksOn {
            EmptyStateView(symbol: "terminal", title: "No terminal sessions right now",
                           message: "Start Claude Code, Codex or Gemini CLI in a terminal. SkyDock shows when it's working, needs you, or finishes.")
        } else {
            EmptyStateView(symbol: "terminal", title: "Terminal sessions are off",
                           message: "Turn them on in Settings → AI → Agents → Terminal to follow Claude Code, Codex and Gemini CLI from the notch.",
                           actionTitle: "Open Settings", action: openAgentSettings)
        }
    }
}

/// One terminal session, in the same shape as a chat row.
struct TerminalSessionRow: View {
    let session: AgentSession
    let agents: AgentService
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.Space.s) {
            SessionStatusIcon(agent: session.agent, state: session.state, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.project)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.islandPrimary)
                    .lineLimit(1)
                // What an agent waiting on you needs is the line that matters: give it room.
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Color.islandSecondary)
                    .lineLimit(session.state == .waiting || session.state == .error ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.xs)
            if hovering {
                HStack(spacing: 0) {
                    // Sessions without a folder (an agent that didn't say) have nothing to open.
                    if session.cwd?.isEmpty == false {
                        IconButton(symbol: "folder", size: 11, help: "Show folder") { agents.openFolder(session) }
                        IconButton(symbol: "chevron.left.forwardslash.chevron.right", size: 11, help: "Open in editor") { agents.openInEditor(session) }
                    }
                    IconButton(symbol: "xmark", size: 10, tint: .islandTertiary, help: "Dismiss") { agents.dismiss(session) }
                }
            } else if session.state == .waiting {
                UIBadge(text: "Needs you", tone: .warning, live: true)
            } else {
                // "10 min ago", like the chat rows: the system's relative
                // style ("10 min, 4 sec") ticks every second and gets cut off.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(HubFormat.relative(session.stateChanged, now: context.date))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Color.islandTertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, DS.Space.xs)
        .background(
            RoundedRectangle.continuous(9)
                .fill(hovering || session.state.needsAttention ? Color.islandFill : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { agents.openInEditor(session) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.agent.displayName), \(session.project), \(SessionStatusIcon.title(session.state))")
        .accessibilityAction(named: "Show Folder") { agents.openFolder(session) }
        .accessibilityAction(named: "Open in Editor") { agents.openInEditor(session) }
        .accessibilityAction(named: "Dismiss") { agents.dismiss(session) }
    }

    private var detail: String {
        var parts: [String] = [session.agent.displayName]
        // "Needs you" already shows at the row's end.
        if session.state != .waiting { parts.append(SessionStatusIcon.title(session.state)) }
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

/// An agent's icon in a ring for its session's state, like `ChatStatusIcon`.
struct SessionStatusIcon: View {
    let agent: AgentKind
    let state: AgentState
    var size: CGFloat = 22
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        ZStack {
            Circle().fill(Color.uiFill)
            switch state {
            case .waiting: Circle().strokeBorder(Color.warning, lineWidth: 1.5)
            case .working: RingSpinnerView(color: NSColor(.uiAccent))
            case .error: Circle().strokeBorder(Color.failure.opacity(0.8), lineWidth: 1.5)
            case .done: Circle().strokeBorder(Color.success.opacity(0.7), lineWidth: 1.5)
            default: EmptyView()
            }
            AgentIcon(kind: agent, size: size * 0.64)
        }
        .frame(width: size, height: size)
        .overlay(alignment: .topTrailing) {
            if differentiateWithoutColor, let glyph = Self.glyph(state) {
                StatusGlyph(symbol: glyph.symbol, tint: glyph.tint, size: size * 0.45)
            }
        }
        .accessibilityHidden(true)
    }

    static func glyph(_ state: AgentState) -> (symbol: String, tint: Color)? {
        switch state {
        case .waiting: return ("hand.raised.fill", .warning)
        case .error: return ("exclamationmark", .failure)
        case .done: return ("checkmark", .success)
        default: return nil
        }
    }

    static func title(_ state: AgentState) -> String {
        switch state {
        case .idle: return "Ready"
        case .working: return "Working"
        case .waiting: return "Needs you"
        case .done: return "Done"
        case .error: return "Error"
        case .ended: return "Ended"
        }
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
    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(pages, id: \.self) { page in
                let selected = page == selection
                Button { withAnimation(reduceMotion ? nil : DS.Motion.selection) { selection = page } } label: {
                    Text(page)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(selected ? Color.islandPrimary : Color.islandSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background {
                            if selected {
                                Color.clear.islandCard(cornerRadius: 6, highlighted: true)
                                    .matchedGeometryEffect(id: "page", in: thumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(RoundedRectangle.continuous(8).fill(Color.islandCard))
    }
}

/// Today's tokens and estimated API value, the week at a glance, and plan-limit windows.
struct UsageSummary: View {
    @ObservedObject var usage: UsageService

    var body: some View {
        if let report = usage.report, !report.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                header(report)
                WeekBars(days: report.days, color: .brandSky)
                    .frame(height: 24)
                    .help("Last 7 days · \(Format.tokens(report.period.tokens.total)) tokens · \(Format.usd(report.period.cost)) API value")
                Spacer(minLength: 0)
                limits(report)
            }
        } else if usage.report == nil {
            VStack(spacing: 6) {
                SpinnerView(color: NSColor(.brandSky)).frame(width: 14, height: 14)
                Text("Reading local logs…").font(.caption).foregroundStyle(Color.islandTertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("No usage this week").font(.callout.weight(.medium)).foregroundStyle(Color.islandSecondary)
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
            Text("Today").font(.caption.weight(.medium)).foregroundStyle(Color.islandTertiary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.usd(today.cost))
                    .font(.title3.weight(.semibold))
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
                         resets: window.end, color: .white)
                    .help("Estimated from the log: Claude's usage limits run in 5-hour windows that start with your first message.")
            }
            if let limits = report.codexLimits {
                ForEach(limits.current(now: now), id: \.title) { window in
                    LimitRow(agent: .codex, title: window.title, value: "\(Int(window.usedPercent.rounded()))%",
                             fraction: window.usedPercent / 100, resets: window.resetsAt,
                             color: window.usedPercent >= UsageService.warningPercent ? .warning : .white)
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
                        .fill(index == days.count - 1 ? color : color.opacity(0.32))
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
                Text(title).font(.caption.weight(.medium)).foregroundStyle(Color.islandSecondary).lineLimit(1)
                Text(value).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Color.islandPrimary)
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
