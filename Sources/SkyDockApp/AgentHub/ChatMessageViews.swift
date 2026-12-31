import AppKit
import SwiftUI
import SkyDockKit

// The rows of a chat transcript: your messages, the agent's answers, the steps in between
// (tool calls and thoughts, folded into one row), plans, approvals, handoffs and errors.

// MARK: - Row

/// What a row can do outside itself.
struct TranscriptActions {
    var openChat: (String) -> Void = { _ in }
    /// Puts text back in the message box (Edit and Send Again).
    var reuse: (String) -> Void = { _ in }
    /// A chat with a model answers its last message again (nil: the chat can't).
    var regenerate: (() -> Void)?
}

struct TranscriptRowView: View {
    let row: TranscriptLayout.Row
    let chat: ChatSession
    /// The first row of the agent's answer to a message: it carries the agent's name.
    let startsTurn: Bool
    /// The newest row while the agent works: its steps show what it's doing now.
    let isLive: Bool
    @ObservedObject var hub: AgentHub
    var compact = false
    var actions = TranscriptActions()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if startsTurn && !compact {
                AgentTurnHeader(chat: chat, date: firstDate)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The last row once the chat has stopped: its answer can be made again.
    private var lastIdleRow: Bool { isLive && !chat.status.isActive }

    private var firstDate: Date? {
        switch row {
        case let .item(item): return item.date
        case let .steps(_, items): return items.first?.date
        }
    }

    @ViewBuilder
    private var content: some View {
        switch row {
        case let .steps(_, items):
            StepsRow(items: items, live: isLive && chat.status.isActive)
        case let .item(item):
            switch item.content {
            case let .user(text, attachments):
                UserBubble(text: text, attachments: attachments, date: item.date, reuse: actions.reuse)
            case let .handoff(note, text):
                HandoffCard(note: note, capsule: text, openChat: actions.openChat)
            case let .assistant(text):
                AssistantMessage(text: text, regenerate: lastIdleRow ? actions.regenerate : nil)
            case let .thought(text):
                ThoughtView(text: text, live: false)
            case let .tool(entry):
                ToolRow(entry: entry)
            case let .plan(lines):
                PlanCard(lines: lines)
            case let .permission(request, decision, decidedBy):
                ChatPermissionRow(request: request, decision: decision, decidedBy: decidedBy, hub: hub)
            case let .error(message):
                // Gateway chats sign in with keys in Settings, not an agent's own sign-in.
                ErrorCard(message: message, provider: chat.transport == .llm ? nil : chat.provider, hub: hub,
                          tryAgain: lastIdleRow ? actions.regenerate : nil)
            case let .info(message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Color.uiMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .textSelection(.enabled)
            case let .handoffSent(message, chatID):
                HandoffSentRow(message: message, chatID: chatID, hub: hub, openChat: actions.openChat)
            case let .turnEnd(reason):
                TurnEndRow(title: Self.title(forStop: reason))
            }
        }
    }

    static func title(forStop reason: String) -> String {
        switch reason {
        case "cancelled": return "Stopped"
        case "max_tokens": return "Stopped: reached its output limit"
        case "max_turn_requests": return "Stopped: reached its step limit"
        case "refusal": return "The agent declined"
        default: return "Stopped (\(reason))"
        }
    }
}

struct AgentTurnHeader: View {
    let chat: ChatSession
    let date: Date?

    var body: some View {
        HStack(spacing: 6) {
            ChatIcon(chat: chat, size: 16)
            Text(chat.agentName).font(.callout.weight(.medium))
            if let date {
                Text(ChatTime.short(date)).font(.caption).foregroundStyle(Color.uiFaint)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

enum ChatTime {
    static func short(_ date: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func full(_ date: Date) -> String { date.formatted(date: .complete, time: .standard) }
}

// MARK: - Messages

struct UserBubble: View {
    let text: String
    let attachments: [String]
    let date: Date?
    var reuse: (String) -> Void = { _ in }
    @State private var expanded = false
    @State private var hovering = false

    private static let foldLines = 14
    private var isLong: Bool { text.count > 1_400 || text.split(separator: "\n", omittingEmptySubsequences: false).count > Self.foldLines }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Spacer(minLength: 72)
            if hovering {
                HStack(spacing: 6) {
                    if let date { Text(ChatTime.short(date)).font(.caption2).foregroundStyle(Color.uiFaint) }
                    CopyButton(text: { text }, label: "Copy message")
                }
                .transition(.opacity)
            }
            VStack(alignment: .trailing, spacing: 5) {
                if !text.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(text)
                            .textSelection(.enabled)
                            .lineLimit(isLong && !expanded ? Self.foldLines : nil)
                            .fixedSize(horizontal: false, vertical: true)
                        if isLong {
                            Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                                .buttonStyle(.uiLink)
                                .font(.caption)
                        }
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    // One tight corner points at who's speaking.
                    .background(UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4,
                                                       topTrailingRadius: 14, style: .continuous).fill(Color.uiFill))
                }
                if !attachments.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(attachments, id: \.self) { name in
                            Label(name, systemImage: "paperclip")
                                .font(.caption)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle.continuous(6).fill(Color.uiFill))
                        }
                    }
                    .foregroundStyle(Color.uiMuted)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onHover { hovering = $0 }
        .help(date.map(ChatTime.full) ?? "")
        .contextMenu {
            Button("Copy") { HubPasteboard.copy(text) }
            Button("Edit and Send Again") { reuse(text) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(text)" + (attachments.isEmpty ? "" : ", attached \(attachments.joined(separator: ", "))"))
        .accessibilityAction(named: "Copy") { HubPasteboard.copy(text) }
        .accessibilityAction(named: "Edit and Send Again") { reuse(text) }
    }
}

struct AssistantMessage: View {
    let text: String
    /// Asks for a new answer (the last answer of a chat with a model).
    var regenerate: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarkdownView(text: text)
                .padding(.trailing, 28)
                .overlay(alignment: .topTrailing) {
                    CopyButton(text: { text }, label: "Copy answer")
                        .opacity(hovering ? 1 : 0)
                        .accessibilityHidden(!hovering)
                }
            if let regenerate {
                // Under the last answer, as in the prototype: copy it or ask for another.
                HStack(spacing: 2) {
                    CopyButton(text: { text }, label: "Copy answer", showsTitle: true)
                    Button(action: regenerate) { Label("New Answer", systemImage: "arrow.clockwise") }
                        .buttonStyle(.uiGhost)
                        .controlSize(.small)
                        .help("Answer the last message again; the new answer replaces this one in what the model remembers")
                }
                .padding(.leading, -8)   // the quiet buttons' own padding, so their icons line up with the text
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copy") { HubPasteboard.copy(text) }
            if let regenerate { Button("New Answer", action: regenerate) }
        }
        .accessibilityAction(named: "Copy") { HubPasteboard.copy(text) }
    }
}

// MARK: - Steps

/// A run of tool calls and thoughts, folded into one line: the kinds of tools as small tiles,
/// then "Read 3 files, ran 2 commands". Unfolded, each call is its own card.
struct StepsRow: View {
    let items: [TranscriptItem]
    /// The agent is working on these right now.
    let live: Bool
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tools: [ToolEntry] {
        items.compactMap { if case let .tool(entry) = $0.content { return entry } else { return nil } }
    }

    private var current: String? {
        guard live else { return nil }
        if let running = tools.last(where: { $0.status == "in_progress" || $0.status == "pending" }) { return running.title }
        return tools.last?.title
    }

    private var isRunning: Bool {
        live && tools.contains { $0.status == "in_progress" || $0.status == "pending" }
    }

    /// The tiles before the line: each kind of tool once, three at most.
    private var kinds: [String] {
        var seen = Set<String>()
        let symbols = tools.map { ToolRow.symbol(for: $0.kind) }.filter { seen.insert($0).inserted }
        return symbols.isEmpty ? ["brain"] : Array(symbols.prefix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : DS.Motion.content) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    HStack(spacing: -5) {
                        ForEach(Array(kinds.enumerated()), id: \.element) { index, symbol in
                            UITile(symbol: symbol, size: 22, tint: .uiMuted).zIndex(Double(-index))
                        }
                    }
                    Group {
                        if isRunning {
                            UIShimmerText(text: TranscriptLayout.summary(of: items))
                        } else {
                            Text(TranscriptLayout.summary(of: items)).foregroundStyle(Color.uiMuted)
                        }
                    }
                        .font(.body)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let current, !expanded {
                        Text(current)
                            .foregroundStyle(Color.uiFaint)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    failedMark
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.uiFaint)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(TranscriptLayout.summary(of: items))
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows each step")
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        switch item.content {
                        case let .tool(entry): ToolRow(entry: entry)
                        case let .thought(text): ThoughtView(text: text, live: false)
                        default: EmptyView()
                        }
                    }
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var failedMark: some View {
        if tools.contains(where: { $0.status == "failed" }) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.warning).accessibilityLabel("Some steps failed")
        }
    }
}

/// One tool call as a card: what kind it is, what it did, and how it went. Its files, changes
/// and output fold out below.
struct ToolRow: View {
    let entry: ToolEntry
    @State private var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(entry: ToolEntry, expandedAtStart: Bool = false) {
        self.entry = entry
        _expanded = State(initialValue: expandedAtStart)
    }

    private var hasDetail: Bool { (entry.output?.isEmpty == false) || !entry.locations.isEmpty || !changes.isEmpty }
    private var changes: [FileDiff] { entry.diffs.filter(\.hasText) }
    /// Lines added and removed across the call's file changes.
    private var counts: (added: Int, removed: Int)? {
        guard !changes.isEmpty else { return nil }
        return changes.map { LineDiff.counts(DiffCache.lines(for: $0)) }.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if hasDetail { withAnimation(reduceMotion ? nil : DS.Motion.content) { expanded.toggle() } }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: Self.symbol(for: entry.kind)).foregroundStyle(Color.uiMuted).frame(width: 16)
                        .accessibilityHidden(true)
                    Text(entry.title).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let counts {
                        DiffCounts(added: counts.added, removed: counts.removed)
                    }
                    statusIcon.frame(width: 14)
                    if hasDetail {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.uiFaint)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                }
                .frame(minHeight: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(entry.title)
            .accessibilityLabel("\(entry.title), \(statusText)" + (counts.map { ", \($0.added) lines added, \($0.removed) removed" } ?? ""))
            if expanded {
                ForEach(entry.locations, id: \.self) { path in
                    HStack(spacing: 4) {
                        Text(path).font(.system(.caption, design: .monospaced)).foregroundStyle(Color.uiMuted)
                            .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            } label: { Image(systemName: "arrow.right.circle") }
                            .buttonStyle(.uiIcon)
                            .help("Show in Finder")
                            .accessibilityLabel("Show in Finder")
                        }
                    }
                    .padding(.leading, 25)
                }
                ForEach(changes, id: \.path) { change in
                    DiffView(diff: change, showsPath: changes.count > 1)
                }
                if let output = entry.output, !output.isEmpty {
                    OutputBox(text: output)
                }
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
        .contentCard(radius: DS.Radius.group, padding: 0)
    }

    private var statusText: String {
        switch entry.status {
        case "completed": return "done"
        case "failed": return "failed"
        case "in_progress": return "running"
        default: return "waiting"
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch entry.status {
        case "completed": Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.uiFaint).accessibilityHidden(true)
        case "failed": Image(systemName: "xmark.circle.fill").foregroundStyle(Color.failure).accessibilityHidden(true)
        case "in_progress": UISpinner(size: 12)
        default: Image(systemName: "circle.dotted").foregroundStyle(Color.uiMuted).accessibilityHidden(true)
        }
    }

    static func symbol(for kind: String?) -> String {
        switch kind {
        case "read": return "doc.text"
        case "edit": return "pencil"
        case "delete": return "trash"
        case "move": return "arrow.right.doc.on.clipboard"
        case "search": return "magnifyingglass"
        case "execute": return "terminal"
        case "fetch": return "globe"
        case "think": return "brain"
        default: return "wrench.and.screwdriver"
        }
    }
}

/// "+12 −3": lines an edit added and removed.
struct DiffCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 4) {
            if added > 0 { Text("+\(added)").foregroundStyle(CodeTheme.added) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(CodeTheme.removed) }
        }
        .font(.caption.monospacedDigit().weight(.medium))
        .accessibilityHidden(true)
    }
}

/// Diffs are compared once, not on every redraw of the transcript.
enum DiffCache {
    private final class Entry {
        let lines: [LineDiff.Line]
        init(_ lines: [LineDiff.Line]) { self.lines = lines }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 200
        return cache
    }()

    static func lines(for diff: FileDiff) -> [LineDiff.Line] {
        var hasher = Hasher()
        hasher.combine(diff.oldText)
        hasher.combine(diff.newText)
        let key = "\(diff.path)\u{0}\(hasher.finalize())" as NSString
        if let hit = cache.object(forKey: key) { return hit.lines }
        let lines = diff.lines()
        cache.setObject(Entry(lines), forKey: key)
        return lines
    }
}

private struct DiffWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// What an agent changed in a file: removed lines on red, added ones on green, line numbers on
/// the left, and long unchanged stretches folded.
struct DiffView: View {
    let diff: FileDiff
    var showsPath = false
    @State private var expanded = false
    @State private var width: CGFloat = 0

    private static let shownLines = 300

    var body: some View {
        let lines = DiffCache.lines(for: diff)
        let shown = expanded ? lines : Array(lines.prefix(Self.shownLines))
        VStack(alignment: .leading, spacing: 0) {
            if showsPath || diff.isNewFile {
                HStack(spacing: 6) {
                    Text((diff.path as NSString).lastPathComponent).font(.caption.weight(.medium))
                    if diff.isNewFile { Text("New file").font(.caption).foregroundStyle(Color.uiMuted) }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.uiFill)
                .help(diff.path)
            }
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                        row(line)
                    }
                }
                // Red and green rows reach the card's edge even when every line is short.
                .frame(minWidth: width, alignment: .leading)
                .padding(.vertical, 4)
            }
            .background(GeometryReader { proxy in
                Color.clear.preference(key: DiffWidthKey.self, value: proxy.size.width)
            })
            .onPreferenceChange(DiffWidthKey.self) { width = $0 }
            if lines.count > Self.shownLines {
                Button(expanded ? "Show less" : "Show all \(lines.count) lines") { expanded.toggle() }
                    .buttonStyle(.uiLink)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
        }
        .contentCard(radius: DS.Radius.control, padding: 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(lines))
    }

    @ViewBuilder
    private func row(_ line: LineDiff.Line) -> some View {
        if line.kind == .gap {
            Text(line.text)
                .font(.caption)
                .foregroundStyle(Color.uiFaint)
                .padding(.leading, 78)
                .padding(.vertical, 3)
        } else {
            HStack(spacing: 0) {
                Text(number(line.kind == .added ? nil : line.oldNumber)).frame(width: 34, alignment: .trailing)
                Text(number(line.kind == .removed ? nil : line.newNumber)).frame(width: 34, alignment: .trailing)
                Text(sign(line.kind)).frame(width: 18)
                    .foregroundStyle(line.kind == .added ? CodeTheme.added : CodeTheme.removed)
                Text(line.text.isEmpty ? " " : line.text)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.trailing, 10)
            }
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(line.kind == .same ? Color.uiMuted : Color.uiInk)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background(line.kind))
        }
    }

    private func number(_ value: Int?) -> String { value.map(String.init) ?? "" }

    private func sign(_ kind: LineDiff.Kind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "−"
        default: return ""
        }
    }

    private func background(_ kind: LineDiff.Kind) -> Color {
        switch kind {
        case .added: return CodeTheme.added.opacity(0.14)
        case .removed: return CodeTheme.removed.opacity(0.14)
        default: return .clear
        }
    }

    private func accessibilityText(_ lines: [LineDiff.Line]) -> String {
        let counts = LineDiff.counts(lines)
        return "Changes to \((diff.path as NSString).lastPathComponent): \(counts.added) lines added, \(counts.removed) removed"
    }
}

/// A tool's output: monospaced, scrollable, with a copy button.
struct OutputBox: View {
    let text: String
    static let limit = 8_000

    var body: some View {
        let shown = text.count > Self.limit ? String(text.prefix(Self.limit)) + "\n…" : text
        ScrollView([.horizontal, .vertical]) {
            Text(shown)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 220)
        .background(RoundedRectangle.continuous(DS.Radius.small).fill(Color.uiFill))
        .overlay(alignment: .topTrailing) {
            CopyButton(text: { text }, label: "Copy output").padding(DS.Space.xs)
        }
    }
}

struct ThoughtView: View {
    let text: String
    let live: Bool
    @State private var expanded = false

    private var preview: String {
        let lines = text.split(whereSeparator: \.isNewline)
        return String((live ? lines.last : lines.first) ?? "").trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "brain").foregroundStyle(Color.uiFaint).frame(width: 14).accessibilityHidden(true)
                    Text(live ? "Thinking…" : "Thought").font(.callout).foregroundStyle(Color.uiMuted)
                    if !expanded {
                        Text(preview).font(.callout).foregroundStyle(Color.uiFaint).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.uiFaint)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(live ? "Thinking" : "Thought")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(Color.uiMuted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 21)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
    }
}

struct PlanCard: View {
    let lines: [PlanLine]

    private var done: Int { lines.filter { $0.status == "completed" }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("Plan").font(.system(size: 14, weight: .medium))
                Spacer()
                Text("\(done) of \(lines.count) done").font(.caption).foregroundStyle(Color.uiFaint).monospacedDigit()
            }
            UIProgressBar(value: Double(done) / Double(max(lines.count, 1)))
                .padding(.bottom, 2)
                .accessibilityHidden(true)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    mark(line.status).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    Text(line.content)
                        .foregroundStyle(line.status == "completed" ? Color.uiFaint : line.status == "in_progress" ? .uiInk : .uiMuted)
                        .fontWeight(line.status == "in_progress" ? .medium : .regular)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(line.status == "completed" ? "done" : line.status == "in_progress" ? "in progress" : "to do")
            }
        }
        .contentCard(padding: 14)
    }

    /// A solid check when done, a ring that turns while it's worked on, an empty ring before.
    @ViewBuilder private func mark(_ status: String?) -> some View {
        Group {
            switch status {
            case "completed":
                Image(systemName: "checkmark.circle.fill").resizable().foregroundStyle(Color.uiInk)
            case "in_progress":
                ZStack {
                    Circle().strokeBorder(Color.uiFillStrong, lineWidth: 1.6)
                    RingSpinnerView(color: NSColor(.uiAccent))
                }
            default:
                Circle().strokeBorder(Color.uiEdgeStrong, lineWidth: 1.4)
            }
        }
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}

// MARK: - Approvals

struct ChatPermissionRow: View {
    let request: PermissionRequest
    let decision: String?
    let decidedBy: String?
    @ObservedObject var hub: AgentHub
    /// Allow works only after the card has been on screen for a moment.
    @State private var armed = false

    var body: some View {
        let open = decision == nil && hub.pending.contains { $0.id == request.id }
        if open {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    PulsingDot(color: .warning).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text("\(request.provider.displayName) needs your input").fontWeight(.medium)
                    Spacer()
                    UIBadge(text: request.project)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                UIHairline()
                VStack(alignment: .leading, spacing: 10) {
                    Text(request.action)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(3)
                        .textSelection(.enabled)
                    if let detail = request.detail, !detail.isEmpty, detail != request.action {
                        Text(detail)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(Color.uiMuted)
                            .textSelection(.enabled)
                            .lineLimit(8)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle.continuous(DS.Radius.small).fill(Color.uiFill))
                    }
                    HStack(spacing: 6) {
                        Button("Allow Once") { hub.respond(request, .allowOnce) }
                            .buttonStyle(.uiPrimary)
                            .disabled(!armed)
                        Button("Allow Session") { hub.respond(request, .allowSession) }
                            .buttonStyle(.uiSecondary)
                            .help("Allow this, and the same kind of request, for the rest of this chat")
                            .disabled(!armed)
                        Spacer()
                        Button("Deny", role: .destructive) { hub.respond(request, .deny) }
                            .buttonStyle(.uiDanger)
                    }
                    .padding(.top, 2)
                }
                .padding(14)
            }
            .contentCard(padding: 0)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Approval needed")
            .onAppear {
                // Already on screen long enough (in the notch, say): ready now. Otherwise after a moment,
                // so a click meant for something else can't approve it as it appears.
                if hub.frontRequest?.id == request.id && hub.isFrontArmed {
                    armed = true
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + AgentHub.armingDelay) { armed = true }
                }
            }
        } else {
            HStack(spacing: 7) {
                Image(systemName: symbol).foregroundStyle(color).frame(width: 14).accessibilityHidden(true)
                Text(request.action).font(.callout).lineLimit(1).truncationMode(.middle)
                Text("·").foregroundStyle(Color.uiFaint)
                Text(outcome).font(.callout).foregroundStyle(Color.uiMuted).lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .help(request.detail ?? request.action)
            .accessibilityElement(children: .combine)
        }
    }

    private var symbol: String {
        switch decision {
        case "deny": return "hand.raised.slash"
        case "allow_once", "allow_session": return "checkmark.shield"
        default: return "questionmark.circle"
        }
    }

    private var color: Color {
        switch decision {
        case "deny": return .failure
        case "allow_once", "allow_session": return .success
        default: return .uiMuted
        }
    }

    private var outcome: String {
        let verb: String
        switch decision {
        case "allow_once": verb = "Allowed once"
        case "allow_session": verb = "Allowed for this chat"
        case "deny": verb = "Denied"
        default: return "Not answered"
        }
        switch decidedBy {
        case "policy": return verb + " by the automation's rules"
        case "timeout": return verb + " (no answer in time)"
        case "skydock": return verb + " by SkyDock (read-only tool)"
        default: return verb
        }
    }
}

// MARK: - Handoffs

/// The first message of a chat another agent handed over: where it came from and what's next,
/// with the summary SkyDock sent folded away.
struct HandoffCard: View {
    let note: HandoffNote
    let capsule: String
    var openChat: (String) -> Void = { _ in }
    @State private var showCapsule = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "arrowshape.turn.up.right.fill").foregroundStyle(Color.uiMuted).accessibilityHidden(true)
                Text("Handed over from").font(.callout).foregroundStyle(Color.uiMuted)
                if let provider = note.fromProvider {
                    AgentIcon(kind: provider.agentKind, size: 14)
                    Text(provider.displayName).font(.callout.weight(.semibold))
                }
                Spacer()
                if let id = note.fromSessionID {
                    Button("Open Earlier Chat") { openChat(id) }
                        .buttonStyle(.uiLink)
                        .font(.caption)
                        .help(note.fromTitle ?? "")
                }
            }
            if let title = note.fromTitle, !title.isEmpty {
                Text("“\(title)”").font(.caption).foregroundStyle(Color.uiMuted).lineLimit(1)
            }
            if let objective = note.objective, !objective.isEmpty {
                labeled("Goal", objective)
            }
            if let instruction = note.instruction, !instruction.isEmpty {
                labeled("Next", instruction)
            }
            DisclosureGroup(isExpanded: $showCapsule) {
                MarkdownView(text: capsule)
                    .padding(10)
                    .background(RoundedRectangle.continuous(DS.Radius.small).fill(Color.uiFill))
            } label: {
                Text("What SkyDock sent").font(.caption).foregroundStyle(Color.uiMuted)
            }
        }
        .contentCard()
        .accessibilityElement(children: .contain)
    }

    private func labeled(_ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Color.uiMuted).frame(width: 34, alignment: .leading)
            Text(text).font(.callout).textSelection(.enabled).lineLimit(6)
        }
    }
}

struct HandoffSentRow: View {
    let message: String
    let chatID: String
    @ObservedObject var hub: AgentHub
    var openChat: (String) -> Void

    var body: some View {
        let exists = hub.chats.contains { $0.id == chatID }
        HStack(spacing: 6) {
            Image(systemName: "arrowshape.turn.up.right.fill").foregroundStyle(Color.uiMuted).accessibilityHidden(true)
            Text(message).font(.caption).foregroundStyle(Color.uiMuted)
            if exists {
                Button("Open") { openChat(chatID) }.buttonStyle(.uiLink).font(.caption)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle.continuous(7).fill(Color.uiFill))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Errors and turn ends

struct ErrorCard: View {
    let message: String
    let provider: AgentProvider?
    @ObservedObject var hub: AgentHub
    /// Sends the message again (a chat with a model, after its last turn failed).
    var tryAgain: (() -> Void)?

    private var offersSignIn: Bool {
        guard let provider else { return false }
        let lower = message.lowercased()
        return (lower.contains("sign in") || lower.contains("log in") || lower.contains("login") || lower.contains("authent"))
            && hub.status(of: provider)?.canSignInInTerminal == true
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.failure).accessibilityHidden(true)
            Text(message).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if offersSignIn, let provider {
                Button("Sign In…") { hub.signIn(provider) }
                    .help("Opens \(provider.agentName)'s sign-in in Terminal")
            }
            if let tryAgain {
                Button("Try Again", action: tryAgain).help("Send your last message again")
            }
            CopyButton(text: { message }, label: "Copy error")
        }
        .contentCard(tone: .danger)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Error: \(message)")
    }
}

struct TurnEndRow: View {
    let title: String

    var body: some View {
        HStack(spacing: 8) {
            VStack { UIHairline() }
            Text(title).font(.caption).foregroundStyle(Color.uiMuted).fixedSize()
            VStack { UIHairline() }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A small pill while the agent works: eight rays light up in turn, and light passes over the
/// words. With Reduce Motion both stay still.
struct WorkingIndicator: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            UISpinner(size: 14)
            UIShimmerText(text: text)
        }
        .padding(.horizontal, 11)
        .frame(height: 32)
        .uiCard(radius: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

// MARK: - Copying

enum HubPasteboard {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// Copies text. Secrets are marked concealed and transient, so clipboard managers
    /// (SkyDock's own history included) don't keep them.
    static func copy(_ text: String, concealed: Bool = false) {
        let board = NSPasteboard.general
        board.clearContents()
        if concealed {
            board.declareTypes([.string, concealedType, transientType], owner: nil)
            board.setData(Data(), forType: concealedType)
            board.setData(Data(), forType: transientType)
        }
        board.setString(text, forType: .string)
    }
}

/// A copy button that says "Copied" for a moment.
struct CopyButton: View {
    let text: () -> String
    var label = "Copy"
    var showsTitle = false
    var concealed = false
    @State private var copied = false

    var body: some View {
        Button {
            HubPasteboard.copy(text(), concealed: concealed)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            if showsTitle {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
            } else {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(copied ? Color.success : Color.uiMuted)
            }
        }
        .buttonStyle(UIButtonStyle(kind: .ghost, square: !showsTitle))
        .controlSize(.small)
        .help(copied ? "Copied" : label)
        .accessibilityLabel(copied ? "Copied" : label)
    }
}

// MARK: - Markdown

/// An agent's reply: headings, paragraphs, lists, quotes, tables and code blocks.
struct MarkdownView: View {
    let text: String

    var body: some View {
        MarkdownBlocksView(blocks: MarkdownCache.shared.blocks(for: text))
    }
}

struct MarkdownBlocksView: View {
    let blocks: [RenderedBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: RenderedBlock) -> some View {
        switch block {
        case let .paragraph(text):
            Text(text).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case let .heading(level, text):
            Text(text)
                .font(level == 1 ? .title2.weight(.semibold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .textSelection(.enabled)
                .padding(.top, level <= 2 ? 4 : 2)
                .accessibilityAddTraits(.isHeader)
        case let .list(items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        marker(for: item)
                        Text(item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * 18)
                }
            }
        case let .quote(text):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color.uiFillStrong).frame(width: 3)
                Text(text).foregroundStyle(Color.uiMuted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        case let .code(code, language):
            CodeBlockView(code: code, language: language)
        case let .table(header, alignments, rows):
            MarkdownTable(header: header, alignments: alignments, rows: rows)
        case .rule:
            UIHairline().padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func marker(for item: RenderedListItem) -> some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? Color.uiInk : .uiFaint)
                .accessibilityLabel(checked ? "Done" : "To do")
        } else if item.isOrdered {
            Text(item.marker).monospacedDigit().foregroundStyle(Color.uiMuted).frame(minWidth: 16, alignment: .trailing)
        } else {
            Text(item.depth == 0 ? "•" : "◦").foregroundStyle(Color.uiMuted).frame(minWidth: 10)
        }
    }
}

struct CodeBlockView: View {
    let code: String
    let language: String
    @State private var expanded = false

    private static let foldLines = 28
    private var lineCount: Int { code.split(separator: "\n", omittingEmptySubsequences: false).count }
    private var isLong: Bool { lineCount > Self.foldLines + 4 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "Code" : language).font(.caption.weight(.medium)).foregroundStyle(Color.uiMuted)
                Spacer()
                CopyButton(text: { code }, label: "Copy code")
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 3)
            .overlay(alignment: .bottom) { UIHairline() }
            ScrollView(.horizontal) {
                Text(CodeTheme.highlighted(shown, language: language))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .lineSpacing(2)
                    .padding(12)
            }
            if isLong {
                Button(expanded ? "Show less" : "Show all \(lineCount) lines") { expanded.toggle() }
                    .buttonStyle(.uiLink)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
        }
        .contentCard(radius: DS.Radius.group, padding: 0)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.isEmpty ? "Code" : "\(language) code")
    }

    private var shown: String {
        guard isLong, !expanded else { return code }
        return code.split(separator: "\n", omittingEmptySubsequences: false).prefix(Self.foldLines).joined(separator: "\n")
    }
}

/// Colours for code: SkyDock's sky for type names, and four more that keep 4.5:1 against the
/// code block in Light and Dark Mode.
enum CodeTheme {
    private final class Entry {
        let text: AttributedString
        init(_ text: AttributedString) { self.text = text }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 200
        return cache
    }()

    static func highlighted(_ code: String, language: String) -> AttributedString {
        let key = (language + "\u{0}" + code) as NSString
        if let hit = cache.object(forKey: key) { return hit.text }
        guard let segments = SyntaxHighlighter.segments(code, language: language) else { return AttributedString(code) }
        var text = AttributedString()
        for segment in segments {
            var piece = AttributedString(segment.text)
            if let kind = segment.kind { piece.foregroundColor = color(for: kind) }
            text += piece
        }
        cache.setObject(Entry(text), forKey: key)
        return text
    }

    static func color(for kind: SyntaxHighlighter.Kind) -> Color {
        switch kind {
        case .keyword: return keyword
        case .string: return string
        case .comment: return comment
        case .number: return number
        case .type: return type
        }
    }

    private static let keyword = dynamic(dark: 0xC79BFF, light: 0x8A35D6)
    private static let string = dynamic(dark: 0x7FD6C2, light: 0x0B7A6C)
    private static let comment = dynamic(dark: 0x8E96A3, light: 0x5F6673)
    private static let number = dynamic(dark: 0xF2B279, light: 0xA8550A)
    private static let type = dynamic(dark: 0x6FB8FF, light: 0x006DCB)
    /// Added and removed lines in a diff.
    static let added = dynamic(dark: 0x5FD37A, light: 0x1F7A35)
    static let removed = dynamic(dark: 0xFF7B72, light: 0xC2271D)

    private static func dynamic(dark: UInt32, light: UInt32) -> Color {
        func rgb(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            rgb(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }
}

struct MarkdownTable: View {
    let header: [AttributedString]
    let alignments: [MarkdownBlock.Alignment]
    let rows: [[AttributedString]]

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { index, cell in
                        Text(cell).font(.callout.weight(.semibold)).gridColumnAlignment(alignment(index))
                    }
                }
                UIHairline()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .contentCard(radius: DS.Radius.group, padding: 0)
    }

    private func alignment(_ index: Int) -> HorizontalAlignment {
        switch index < alignments.count ? alignments[index] : .leading {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

struct RenderedListItem {
    var marker: String
    var text: AttributedString
    var depth: Int
    var checked: Bool?
    var isOrdered: Bool
}

enum RenderedBlock {
    case paragraph(AttributedString)
    case heading(Int, AttributedString)
    case list([RenderedListItem])
    case quote(AttributedString)
    case code(String, language: String)
    case table(header: [AttributedString], alignments: [MarkdownBlock.Alignment], rows: [[AttributedString]])
    case rule

    static func make(_ text: String) -> [RenderedBlock] {
        MarkdownParser.blocks(text).map { block in
            switch block {
            case let .paragraph(text): return .paragraph(inline(text))
            case let .heading(level, text): return .heading(level, inline(text))
            case let .list(items):
                return .list(items.map {
                    RenderedListItem(marker: $0.marker, text: inline($0.text), depth: $0.depth, checked: $0.checked,
                                     isOrdered: $0.isOrdered)
                })
            case let .quote(text): return .quote(inline(text))
            case let .code(code, language): return .code(code, language: language)
            case let .table(header, alignments, rows):
                return .table(header: header.map(inline), alignments: alignments, rows: rows.map { $0.map(inline) })
            case .rule: return .rule
            }
        }
    }

    /// Bold, italics, code spans and links; code spans get a faint background.
    static func inline(_ text: String) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        options.failurePolicy = .returnPartiallyParsedIfPossible
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        let codeRanges = result.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        for range in codeRanges {
            result[range][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = Color.uiFill
        }
        return result
    }
}

/// Parsed replies, so redrawing a long chat doesn't parse the same Markdown again.
final class MarkdownCache {
    static let shared = MarkdownCache()

    private final class Entry {
        let blocks: [RenderedBlock]
        init(_ blocks: [RenderedBlock]) { self.blocks = blocks }
    }

    private let cache = NSCache<NSString, Entry>()

    init() { cache.countLimit = 500 }

    func blocks(for text: String) -> [RenderedBlock] {
        let key = text as NSString
        if let hit = cache.object(forKey: key) { return hit.blocks }
        let blocks = RenderedBlock.make(text)
        cache.setObject(Entry(blocks), forKey: key)
        return blocks
    }
}
