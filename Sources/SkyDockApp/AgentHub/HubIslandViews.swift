import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

// MARK: - Compact island

/// Provider badges side by side, each in a ring: spinning while it works, amber while it waits.
struct ProviderBadgeRow: View {
    let badges: [ProviderBadge]
    var size: CGFloat = 20

    var body: some View {
        HStack(spacing: -size * 0.28) {
            ForEach(Array(badges.prefix(3).enumerated()), id: \.offset) { index, badge in
                ProviderBadgeView(badge: badge, size: size * 0.82)
                    .zIndex(Double(10 - index))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badges.map { "\($0.kind.displayName) \($0.waiting ? "waiting" : "working")" }.joined(separator: ", "))
    }
}

struct ProviderBadgeView: View {
    let badge: ProviderBadge
    var size: CGFloat = 18
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        ZStack {
            Circle().fill(Color.islandBackground).frame(width: size + 5, height: size + 5)
            if badge.waiting {
                Circle().strokeBorder(Color.warning, lineWidth: 1.6).frame(width: size + 5, height: size + 5)
            } else {
                Circle().strokeBorder(badge.kind.tint.opacity(0.25), lineWidth: 1.6).frame(width: size + 5, height: size + 5)
                SpinnerView(color: NSColor(badge.kind.tint)).frame(width: size + 5, height: size + 5)
            }
            AgentIcon(kind: badge.kind, size: size * 0.72)
        }
        .frame(width: size + 5, height: size + 5)
        .overlay(alignment: .topTrailing) {
            // Waiting is a yellow ring: with Differentiate Without Color, a hand says it too.
            if differentiateWithoutColor && badge.waiting {
                StatusGlyph(symbol: "hand.raised.fill", tint: .warning, size: size * 0.5)
            }
        }
    }
}

/// A small symbol on an icon's corner, for states otherwise shown only by color.
struct StatusGlyph: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 9

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.62, weight: .bold))
            .foregroundStyle(Color.islandBackground)
            .frame(width: size, height: size)
            .background(Circle().fill(tint))
            .offset(x: size * 0.25, y: -size * 0.25)
            .accessibilityHidden(true)
    }
}

/// "2 running · 1 waiting" in the compact island's right ear.
struct HubCountsView: View {
    let running: Int
    let waiting: Int

    var body: some View {
        HStack(spacing: 5) {
            if waiting > 0 {
                PulsingDot(color: .warning).frame(width: 6, height: 6)
            }
            Text(ChatGrouping.countText(running: running, waiting: waiting))
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(waiting > 0 ? Color.warning : Color.islandPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

// MARK: - Approval card

/// The interrupt that drops from the notch when an agent asks to do something:
/// "Provider · Project · Action", with Allow Once (⌘↵), Allow Session (⇧⌘↵) and Deny (⌘⌫).
struct ApprovalCardView: View {
    @ObservedObject var model: NotchViewModel
    let prompt: ApprovalPrompt
    @ObservedObject var hub: AgentHub
    @EnvironmentObject var settings: SettingsStore
    @State private var armed = false

    private var request: PermissionRequest { prompt.request }

    var body: some View {
        let showKeys = settings.prefs.permissionHotkeysEnabled
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                AgentIcon(kind: request.provider.agentKind, size: min(20, model.notchHeight - 10))
                    .padding(.leading, 16)
                Spacer(minLength: 0)
                if prompt.total > 1 {
                    Text("1 of \(prompt.total)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.islandTertiary)
                        .padding(.trailing, 6)
                }
                PulsingDot(color: .warning).frame(width: 7, height: 7).padding(.trailing, 18)
            }
            .frame(height: model.notchHeight)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(header)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.islandSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    IconButton(symbol: "arrow.up.forward.app", size: 10, tint: .islandTertiary, help: "Open the chat") {
                        hub.openChat(request.sessionID)
                    }
                }
                Text(request.action)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.islandPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = request.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Color.islandSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    ApprovalButton(title: "Deny", keys: showKeys ? "⌘⌫" : nil, tint: .failure, prominent: false, enabled: true) {
                        hub.respond(request, .deny)
                    }
                    Spacer(minLength: 0)
                    ApprovalButton(title: "Allow Session", keys: showKeys ? "⇧⌘↵" : nil, tint: .white, prominent: false,
                                   enabled: armed) {
                        hub.respond(request, .allowSession)
                    }
                    .help("Allow this and the same kind of request for the rest of the chat")
                    ApprovalButton(title: "Allow Once", keys: showKeys ? "⌘↵" : nil, tint: .brandSky, prominent: true,
                                   enabled: armed) {
                        hub.respond(request, .allowOnce)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear(perform: arm)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(request.provider.displayName) asks: \(request.action). \(request.project)")
    }

    private var header: String {
        var parts = [request.provider.displayName, request.project]
        if let by = request.requestedBy { parts.append("for \(by)") }
        return parts.joined(separator: " · ")
    }

    private func arm() {
        let remaining = AgentHub.armingDelay - Date().timeIntervalSince(prompt.shownAt)
        if remaining <= 0 {
            armed = true
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { armed = true }
        }
    }
}

private struct ApprovalButton: View {
    let title: String
    let keys: String?
    let tint: Color
    let prominent: Bool
    let enabled: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.callout.weight(.semibold))
                if let keys {
                    Text(keys).font(.caption2.weight(.semibold)).opacity(0.7)
                }
            }
            .padding(.horizontal, 4)
        }
        .buttonStyle(IslandButtonStyle(padding: 5, cornerRadius: 100, prominent: true,
                                       tint: prominent ? tint : (tint == .white ? .white : tint), fillStrength: prominent ? 1 : 0.6))
        // The button style dims a disabled button itself.
        .disabled(!enabled)
        .animation(reduceMotion ? nil : DS.Motion.content, value: enabled)
    }
}

// MARK: - Agents tab

/// The Agents tab's main card: the Agent Hub's chats and automations, and coding agents
/// running in a terminal once their hooks are on (Settings → AI → Agents → Terminal).
struct AgentHubCard: View {
    @ObservedObject var hub: AgentHub
    @ObservedObject var agents: AgentService
    var openAgentSettings: () -> Void = {}
    @State private var page = Page.chats
    /// The page a newly shown card opens on (snapshots only).
    static var initialPage: Page?

    enum Page: String, CaseIterable {
        case chats = "Chats", automations = "Automations", terminal = "Terminal"
    }

    /// Terminal shows once hooks are on, a session has reported in, or an agent runs in a terminal.
    private var showsTerminal: Bool { agents.isFollowingTerminals || !agents.detected.isEmpty }
    private var pages: [Page] { showsTerminal ? Page.allCases : [.chats, .automations] }
    private var shownPage: Page { pages.contains(page) ? page : .chats }

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    PageSwitcher(pages: pages.map(\.rawValue),
                                 selection: Binding(get: { shownPage.rawValue }, set: { page = Page(rawValue: $0) ?? .chats }))
                        .frame(maxWidth: showsTerminal ? 300 : 260)
                    Spacer(minLength: 0)
                    switch shownPage {
                    case .chats:
                        IconButton(symbol: "square.and.pencil", size: 12, help: "New chat") { hub.compose(with: []) }
                        IconButton(symbol: "macwindow", size: 12, help: "Open in a window") { hub.openChat(nil) }
                    case .automations:
                        IconButton(symbol: "macwindow", size: 12, help: "Open in a window") { hub.openChat(nil) }
                    case .terminal:
                        if agents.sessions.contains(where: { $0.state == .done || $0.state == .error || $0.state == .idle }) {
                            IconButton(symbol: "checkmark.circle", size: 12, help: "Clear finished sessions") { agents.clearFinished() }
                        }
                        IconButton(symbol: "gearshape", size: 12, help: "Terminal session settings", action: openAgentSettings)
                    }
                }
                switch shownPage {
                case .chats: content { HubChatsPage(hub: hub) }
                case .automations: content { HubAutomationsPage(hub: hub) }
                case .terminal: TerminalSessionsPage(agents: agents, openAgentSettings: openAgentSettings)
                }
            }
        }
        .onAppear {
            if let initial = Self.initialPage {
                page = initial
            } else if hub.connection == .off, showsTerminal {
                // With the hub off, terminal sessions are what this tab has to show.
                page = .terminal
            }
        }
    }

    @ViewBuilder
    private func content<Content: View>(@ViewBuilder _ body: () -> Content) -> some View {
        switch hub.connection {
        case .connected:
            body()
        case .connecting:
            VStack(spacing: 6) {
                SpinnerView(color: .white).frame(width: 14, height: 14)
                Text("Starting SkyDock's agent service…").font(.caption).foregroundStyle(Color.islandTertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .off:
            EmptyStateView(symbol: "sparkles", title: "Agents are off",
                           message: "Turn on “Run agents from SkyDock” in Settings → AI → Agents to run Claude, GPT, Gemini and Antigravity from here. To follow agents you run in a terminal, turn them on in Settings → AI → Agents → Terminal.")
        case let .failed(message):
            EmptyStateView(symbol: "exclamationmark.triangle", title: "The agent service isn't running", message: message,
                           actionTitle: "Try Again") { hub.restartService() }
        }
    }
}

/// Chats in the island: search, grouped by project, with Open, Stop and Delete.
struct HubChatsPage: View {
    @ObservedObject var hub: AgentHub
    @State private var query = ""
    @State private var byProject = true

    private var visible: [ChatSession] {
        hub.chats.filter { !$0.archived && ChatGrouping.matches($0, query: query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                IslandSearchField(placeholder: "Search chats", text: $query)
                IconButton(symbol: byProject ? "folder" : "clock", size: 12,
                           help: byProject ? "Grouped by project (click for most recent first)" : "Most recent first (click to group by project)") {
                    byProject.toggle()
                }
            }
            if visible.isEmpty {
                if query.isEmpty {
                    EmptyStateView(symbol: "bubble.left.and.text.bubble.right", title: "No chats yet",
                                   message: "Start one with Claude, GPT or Gemini in any folder, or drop files here.",
                                   actionTitle: "New Chat") { hub.compose(with: []) }
                } else {
                    EmptyStateView(symbol: "magnifyingglass", title: "No chats match")
                }
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if byProject {
                            ForEach(ChatGrouping.byProject(visible), id: \.title) { group in
                                Text(group.title)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.islandTertiary)
                                    .padding(.leading, 6)
                                    .padding(.top, 3)
                                ForEach(group.chats) { chat in HubChatRow(chat: chat, hub: hub) }
                            }
                        } else {
                            ForEach(visible) { chat in HubChatRow(chat: chat, hub: hub) }
                        }
                    }
                }
                .scrollBounceDisabled()
                .scrollEdgeFade()
            }
        }
    }
}

struct HubChatRow: View {
    let chat: ChatSession
    @ObservedObject var hub: AgentHub
    @State private var hovering = false
    @State private var confirmDelete = false
    @State private var dropTargeted = false

    private var waiting: Bool { chat.status == .awaitingApproval || hub.hasPending(chat.id) }

    var body: some View {
        HStack(spacing: 8) {
            ChatStatusIcon(chat: chat, waiting: waiting, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.islandPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Color.islandSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovering {
                HStack(spacing: 0) {
                    IconButton(symbol: "arrow.up.forward.app", size: 11, help: "Open") { hub.openChat(chat.id) }
                    if chat.status.isActive {
                        IconButton(symbol: "stop.fill", size: 10, help: "Stop") { hub.cancel(chat) }
                    }
                    IconButton(symbol: confirmDelete ? "trash.fill" : "trash", size: 10,
                               tint: confirmDelete ? .failure : .islandTertiary,
                               help: confirmDelete ? "Click again to delete" : "Delete") {
                        if confirmDelete { hub.delete(chat) } else { confirmDelete = true }
                    }
                }
            } else if waiting {
                Text("Needs you").font(.caption2.weight(.bold)).foregroundStyle(Color.warning)
            } else {
                Text(HubFormat.relative(chat.updatedAt))
                    .font(.system(.caption2, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.islandTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(dropTargeted ? DockTab.agents.tint.opacity(0.22)
                      : waiting ? Color.warning.opacity(0.1) : (hovering ? Color.islandFill : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if !inside { confirmDelete = false }
        }
        .onTapGesture { hub.openChat(chat.id) }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            FileDrops.load(providers) { urls in hub.attachHandler?(chat.id, urls) }
            return true
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(chat.agentName), \(chat.title), \(chat.projectName)\(waiting ? ", needs you" : "")")
        .accessibilityAction(named: "Open") { hub.openChat(chat.id) }
        .accessibilityActions {
            // The hover Stop button, for VoiceOver, which never hovers. Delete stays out: here it is a
            // second click away, and the chat window's list asks before deleting.
            if chat.status.isActive { Button("Stop") { hub.cancel(chat) } }
        }
    }

    private var subtitle: String {
        var parts = [chat.agentName, chat.projectName]
        if let error = chat.lastError, chat.status == .error { parts.append(error) }
        else if let message = chat.lastMessage, !message.isEmpty { parts.append(message) }
        return parts.joined(separator: " · ")
    }
}

/// A provider's icon in a ring for the chat's state.
struct ChatStatusIcon: View {
    let chat: ChatSession
    let waiting: Bool
    var size: CGFloat = 22
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        ZStack {
            Circle().fill(chat.provider.agentKind.tint.opacity(0.14))
            if waiting {
                Circle().strokeBorder(Color.warning, lineWidth: 1.5)
            } else if chat.status == .running {
                SpinnerView(color: NSColor(chat.provider.agentKind.tint))
            } else if chat.status == .error {
                Circle().strokeBorder(Color.failure.opacity(0.8), lineWidth: 1.5)
            }
            ChatIcon(chat: chat, size: size * 0.64)
        }
        .frame(width: size, height: size)
        .overlay(alignment: .topTrailing) {
            // Waiting and failed are rings told apart by color: add a symbol when color isn't enough.
            if differentiateWithoutColor && waiting {
                StatusGlyph(symbol: "hand.raised.fill", tint: .warning, size: size * 0.45)
            } else if differentiateWithoutColor && chat.status == .error {
                StatusGlyph(symbol: "exclamationmark", tint: .failure, size: size * 0.45)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if chat.transport == .a2a {
                Image(systemName: "network")
                    .font(.system(size: size * 0.32, weight: .bold))
                    .foregroundStyle(Color.islandSecondary)
                    .background(Circle().fill(Color.islandBackground).padding(-1.5))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Automations in the island: schedule, last run, Run Now and Pause.
struct HubAutomationsPage: View {
    @ObservedObject var hub: AgentHub

    var body: some View {
        if hub.automations.isEmpty {
            EmptyStateView(symbol: "clock.arrow.2.circlepath", title: "No automations yet",
                           message: "Run an agent on a schedule, a shortcut, a folder change or a webhook. Each run works in its own git worktree.",
                           actionTitle: "New Automation") { hub.openAutomationsHandler?(nil) }
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 3) {
                    ForEach(hub.automations) { item in HubAutomationRow(item: item, hub: hub) }
                }
            }
            .scrollBounceDisabled()
            .scrollEdgeFade()
        }
    }
}

struct HubAutomationRow: View {
    let item: HubAutomation
    @ObservedObject var hub: AgentHub
    @State private var hovering = false

    var body: some View {
        let automation = item.automation
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(automation.provider.agentKind.tint.opacity(0.14))
                Image(systemName: HubFormat.symbol(for: automation.trigger))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(automation.enabled ? automation.provider.agentKind.tint : Color.islandTertiary)
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(automation.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(automation.enabled ? Color.islandPrimary : Color.islandTertiary)
                    .lineLimit(1)
                Text(HubFormat.triggerSummary(item))
                    .font(.caption)
                    .foregroundStyle(Color.islandSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovering {
                HStack(spacing: 0) {
                    if let sessionID = item.lastRun?.sessionID {
                        IconButton(symbol: "text.alignleft", size: 11, help: item.isRunning ? "Live output" : "Last run's output") {
                            hub.openChat(sessionID)
                        }
                    }
                    if item.isRunning, let runID = item.activeRunID {
                        IconButton(symbol: "stop.fill", size: 10, help: "Stop") { hub.cancelRun(runID) }
                    } else {
                        IconButton(symbol: "play.fill", size: 10, help: "Run now") { hub.runAutomation(item) }
                    }
                    IconButton(symbol: automation.enabled ? "pause.fill" : "playpause", size: 10,
                               help: automation.enabled ? "Pause" : "Resume") {
                        hub.setAutomation(item, enabled: !automation.enabled)
                    }
                }
            } else {
                RunBadge(run: item.lastRun, running: item.isRunning)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Color.islandFill : Color.clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { hub.openAutomationsHandler?(item.id) }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if let sessionID = item.lastRun?.sessionID {
                Button(item.isRunning ? "Live Output" : "Last Run's Output") { hub.openChat(sessionID) }
            }
            if item.isRunning, let runID = item.activeRunID {
                Button("Stop") { hub.cancelRun(runID) }
            } else {
                Button("Run Now") { hub.runAutomation(item) }
            }
            Button(automation.enabled ? "Pause" : "Resume") { hub.setAutomation(item, enabled: !automation.enabled) }
        }
    }
}

/// The last run's outcome: a spinner while it runs, else an icon and how long ago.
struct RunBadge: View {
    let run: AutomationRun?
    let running: Bool

    var body: some View {
        HStack(spacing: 4) {
            if running {
                SpinnerView(color: NSColor(DockTab.agents.tint)).frame(width: 9, height: 9)
                Text("Running").font(.caption2.weight(.bold)).foregroundStyle(DockTab.agents.tint)
            } else if let run {
                Image(systemName: HubFormat.symbol(for: run.status))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(HubFormat.color(for: run.status))
                Text(HubFormat.relative(run.finishedAt ?? run.startedAt))
                    .font(.system(.caption2, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.islandTertiary)
            } else {
                Text("Never run").font(.caption2).foregroundStyle(Color.islandTertiary)
            }
        }
        .lineLimit(1)
        .help(run.map { "Last run: \(HubFormat.title(for: $0.status))" } ?? "")
    }
}

// MARK: - Shared helpers

enum HubFormat {
    static func relative(_ date: Date, now: Date = Date()) -> String {
        if abs(now.timeIntervalSince(date)) < 60 { return "now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }

    static func symbol(for trigger: AutomationTrigger) -> String {
        switch trigger {
        case .manual: return "hand.tap.fill"
        case .cron: return "calendar.badge.clock"
        case .hotkey: return "keyboard.fill"
        case .fsevent: return "folder.fill.badge.gearshape"
        case .webhook: return "link"
        }
    }

    static func symbol(for status: AutomationRun.Status) -> String {
        switch status {
        case .queued: return "clock"
        case .running: return "play.circle.fill"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .timedOut: return "clock.badge.exclamationmark.fill"
        case .cancelled: return "stop.circle.fill"
        case .skipped: return "forward.end.circle.fill"
        }
    }

    static func color(for status: AutomationRun.Status) -> Color {
        switch status {
        case .succeeded: return .success
        case .failed: return .failure
        case .timedOut: return .warning
        case .running, .queued: return DockTab.agents.tint
        case .cancelled, .skipped: return .islandTertiary
        }
    }

    static func title(for status: AutomationRun.Status) -> String {
        switch status {
        case .queued: return "Queued"
        case .running: return "Running"
        case .succeeded: return "Succeeded"
        case .failed: return "Failed"
        case .timedOut: return "Timed out"
        case .cancelled: return "Stopped"
        case .skipped: return "Skipped (already running)"
        }
    }

    static func triggerSummary(_ item: HubAutomation) -> String {
        let automation = item.automation
        var text: String
        switch automation.trigger {
        case .manual:
            text = "Run by hand"
        case .cron:
            let expression = automation.triggerConfig["expression"]?.stringValue
            text = expression.flatMap { try? CronSchedule($0).summary() } ?? expression.map { "Schedule \($0)" } ?? "Schedule"
            if automation.enabled, let next = item.nextRunAt {
                text += " · next \(relative(next))"
            }
        case .hotkey:
            if let code = automation.triggerConfig["keyCode"]?.intValue, let modifiers = automation.triggerConfig["modifiers"]?.intValue {
                text = "Shortcut \(KeyCombo(keyCode: UInt32(code), modifiers: UInt32(modifiers)).displayString)"
            } else {
                text = "Shortcut"
            }
        case .fsevent:
            let path = automation.triggerConfig["path"]?.stringValue ?? automation.workspacePath
            text = "When files in “\((path as NSString).lastPathComponent)” change"
        case .webhook:
            text = "Webhook"
        }
        if !automation.enabled { text = "Paused · " + text }
        return text
    }
}

/// Reads file URLs from a drop.
enum FileDrops {
    static func load(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { if !urls.isEmpty { completion(urls) } }
    }
}
