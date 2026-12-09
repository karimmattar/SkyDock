import AppKit
import SwiftUI
import SkyDockKit

/// Live status of AI coding agents (Claude Code, Codex, Gemini CLI, Cursor…) fed by hooks.
struct AgentsTab: View {
    @ObservedObject var agents: AgentService
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        HStack(spacing: 12) {
            sessionsCard.frame(maxWidth: .infinity)
            HooksCard(agents: agents).frame(width: 206)
        }
        .onAppear {
            agents.subscribe()
            agents.refreshInstallState()
        }
        .onDisappear { agents.unsubscribe() }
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
                    Image(systemName: process.agent.symbol).foregroundStyle(process.agent.tint).frame(width: 18)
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
    @EnvironmentObject var settings: SettingsStore
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                Circle().fill(session.agent.tint.opacity(0.16)).frame(width: 30, height: 30)
                Image(systemName: session.agent.symbol)
                    .font(.headline)
                    .foregroundStyle(session.agent.tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.project)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.islandPrimary)
                        .lineLimit(1)
                    StatePill(state: session.state)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Color.islandSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovering {
                HStack(spacing: 0) {
                    IconButton(symbol: "folder", size: 11, help: "Show folder") { agents.openFolder(session) }
                    IconButton(symbol: "chevron.left.forwardslash.chevron.right", size: 11, help: "Open in editor") { agents.openInEditor(session) }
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
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        HStack(spacing: 4) {
            switch state {
            case .working:
                SpinnerView(color: NSColor(settings.accent)).frame(width: 8, height: 8)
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
        case .working: return settings.accent
        case .waiting: return .warning
        case .done: return .success
        case .error: return .failure
        case .ended: return .islandTertiary
        }
    }
}

/// One-click hook installation for the supported CLIs.
struct HooksCard: View {
    @ObservedObject var agents: AgentService
    @EnvironmentObject var settings: SettingsStore
    @State private var busy: AgentKind?
    @State private var message: String?

    private static let supported: [AgentKind] = [.claude, .codex, .gemini]

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                SectionLabel(title: "Hooks", symbol: "link")
                ForEach(Self.supported, id: \.self) { agent in
                    HStack(spacing: 8) {
                        Image(systemName: agent.symbol).font(.subheadline.weight(.bold)).foregroundStyle(agent.tint).frame(width: 16)
                        Text(agent.displayName).font(.subheadline.weight(.medium)).foregroundStyle(Color.islandPrimary).lineLimit(1)
                        Spacer(minLength: 0)
                        if busy == agent {
                            SpinnerView(color: .white).frame(width: 12, height: 12)
                        } else {
                            Toggle("", isOn: Binding(get: { agents.installed[agent] ?? false }, set: { set(agent, $0) }))
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .labelsHidden()
                                .tint(settings.accent)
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
    }

    private func set(_ agent: AgentKind, _ install: Bool) {
        busy = agent
        agents.setHooks(agent, installed: install) { success, text in
            busy = nil
            message = success ? text : "⚠️ " + text
        }
    }
}
