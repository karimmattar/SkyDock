import AppKit
import SwiftUI
import SkyDockKit

/// ⌘K in the Agents window: find any chat by its title, project, agent or the words in it, or
/// run a command, without leaving the keyboard. Ranking is `ChatGrouping.ranked` (SkyDockKit).
struct HubSearchSheet: View {
    @ObservedObject var model: HubWindowModel
    @ObservedObject var hub: AgentHub
    let services: AppServices
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection = 0
    @State private var contentMatches: Set<String> = []
    @State private var contentSearch: DispatchWorkItem?
    @State private var keyMonitor: Any?
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        var chat: ChatSession?
        var symbol = "command"
        var shortcut: String?
        let run: () -> Void
    }

    private var chats: [Item] {
        ChatGrouping.ranked(hub.chats, query: query, contentMatches: contentMatches, limit: query.isEmpty ? 6 : 12).map { chat in
            var detail = chat.projectName + " · " + chat.agentName + " · " + ChatTime.short(chat.updatedAt)
            if chat.archived { detail += " · Archived" }
            return Item(id: "chat:" + chat.id, title: chat.title, detail: detail, chat: chat) {
                model.section = .chats
                model.selectedChatID = chat.id
            }
        }
    }

    private var commands: [Item] {
        var all: [Item] = [
            Item(id: "new-chat", title: "New Chat", detail: "Ask a model or give an agent a task", symbol: "square.and.pencil",
                 shortcut: "⌘N") {
                model.section = .chats
                model.selectedChatID = nil
                model.startFocus += 1
            },
            Item(id: "new-automation", title: "New Automation", detail: "Run an agent on a schedule, a shortcut or a change",
                 symbol: "clock.badge.plus") {
                model.section = .automations
                model.selectedAutomationID = nil
                model.automationDraft = AutomationDraftFactory.make(hub: hub)
            },
            Item(id: "archived", title: model.showArchived ? "Hide Archived Chats" : "Show Archived Chats",
                 detail: "In the chat list", symbol: "archivebox") {
                model.showArchived.toggle()
            },
            Item(id: "quick-ask", title: "Quick Ask", detail: "Ask from any app with the text you selected", symbol: "sparkles",
                 shortcut: services.settings.prefs.quickAskHotkeyEnabled ? services.settings.prefs.quickAskHotkey.displayString : nil) {
                services.showQuickAsk()
            },
            Item(id: "gateway", title: "Model Settings", detail: "Providers, keys, default models, routes and limits", symbol: "point.3.connected.trianglepath.dotted") {
                services.openSettings(.gateway)
            },
            Item(id: "hub-settings", title: "Agent Settings", detail: "Agents, sign-in, approvals and automations", symbol: "gearshape") {
                services.openSettings(.agentHub)
            },
            Item(id: "tools-settings", title: "MCP Tools Settings", detail: "MCP servers, profiles and secrets", symbol: "wrench.and.screwdriver") {
                services.openSettings(.aiTools)
            },
        ]
        if let chat = hub.chats.first(where: { $0.id == model.selectedChatID }), chat.hasFolder, chat.transport == .acp {
            all.insert(Item(id: "project", title: "Project Settings…", detail: "Instructions and defaults for \(chat.projectName)",
                            symbol: "folder.badge.gearshape") {
                model.project = ProjectRef(path: chat.workspacePath)
            }, at: 2)
        }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return all }
        return all.filter { $0.title.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private var items: [Item] { chats + commands }

    var body: some View {
        let chats = self.chats, commands = self.commands
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
                TextField("Search chats and commands", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($focused)
                    .onSubmit { run(at: selection) }
                    .accessibilityLabel("Search chats and commands")
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if !chats.isEmpty {
                            header(query.isEmpty ? "Recent" : "Chats")
                            ForEach(Array(chats.enumerated()), id: \.element.id) { index, item in
                                row(item, index: index)
                            }
                        }
                        if !commands.isEmpty {
                            header("Commands")
                            ForEach(Array(commands.enumerated()), id: \.element.id) { offset, item in
                                row(item, index: chats.count + offset)
                            }
                        }
                        if chats.isEmpty && commands.isEmpty {
                            Text("Nothing matches “\(query)”.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 30)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: selection) { index in
                    let all = items
                    if all.indices.contains(index) { proxy.scrollTo(all[index].id) }
                }
            }
            Divider()
            HStack(spacing: 14) {
                Text("↑↓ Choose").foregroundStyle(.tertiary)
                Text("↩ Open").foregroundStyle(.tertiary)
                Text("esc Close").foregroundStyle(.tertiary)
                Spacer()
                if query.trimmingCharacters(in: .whitespaces).count >= 2 {
                    Text("Also searches what was said in each chat").foregroundStyle(.tertiary)
                }
            }
            .font(.caption)
            .padding(.horizontal, 16)
            .frame(height: 30)
        }
        .frame(width: 620, height: 460)
        .onAppear {
            focused = true
            installKeys()
        }
        .onDisappear(perform: removeKeys)
        .onChange(of: query) { text in
            selection = 0
            searchConversations(text)
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func row(_ item: Item, index: Int) -> some View {
        let selected = index == selection
        return HStack(spacing: 10) {
            Group {
                if let chat = item.chat {
                    ChatIcon(chat: chat, size: 22)
                } else {
                    Image(systemName: item.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle.continuous(6).fill(Color.primary.opacity(0.06)))
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let shortcut = item.shortcut {
                Text(shortcut).font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle.continuous(8).fill(selected ? Color.accentColor.opacity(0.18) : .clear))
        .contentShape(Rectangle())
        .id(item.id)
        .onHover { if $0 { selection = index } }
        .onTapGesture { run(at: index) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { run(at: index) }
    }

    private func run(at index: Int) {
        let all = items
        guard all.indices.contains(index) else { return }
        dismiss()
        // After the sheet is gone, so a command that opens another sheet or window can.
        DispatchQueue.main.async { all[index].run() }
    }

    private func installKeys() {
        removeKeys()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 125: // ↓
                selection = min(selection + 1, max(items.count - 1, 0))
                return nil
            case 126: // ↑
                selection = max(selection - 1, 0)
                return nil
            case 53: // esc
                dismiss()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Words in messages and answers, a moment after typing stops (the daemon searches them).
    private func searchConversations(_ text: String) {
        contentSearch?.cancel()
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 2 else {
            contentMatches = []
            return
        }
        let work = DispatchWorkItem {
            hub.call(DaemonMethod.sessionsList, ["query": .string(words), "includeArchived": true, "limit": 300]) { result in
                guard case let .success(value) = result, query.trimmingCharacters(in: .whitespacesAndNewlines) == words else { return }
                contentMatches = Set(((try? value["sessions"]?.decode([ChatSession].self)) ?? []).map(\.id))
            }
        }
        contentSearch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
}
