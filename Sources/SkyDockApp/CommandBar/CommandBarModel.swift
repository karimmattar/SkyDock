import AppKit
import Combine
import SwiftUI
import SkyDockKit

/// One row of the Command Bar.
struct CommandItem: Identifiable {
    enum Icon {
        case symbol(String, Color)
        case app(path: String)
        case swatch(Color)
    }

    let id: String
    var title: String
    var subtitle: String?
    /// Right-hand label: Application, Command, System…
    var kind: String
    var icon: Icon
    var keywords: [String] = []
    /// When set, the first ↩ shows this text and only a second ↩ runs the item (destructive actions).
    var confirmation: String?
    /// Runs after the bar has closed, so the previously active app has focus again.
    var run: () -> Void
}

/// State and search of the Command Bar. All candidates are built on the main thread from
/// in-memory data (the app list is scanned once in the background), so typing stays instant.
final class CommandBarModel: ObservableObject {
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            returnNeedsInteraction = false
            refreshResults()
        }
    }
    /// Set when a `skydock://` link opened the bar: Return does nothing until the person moves
    /// the selection or types, so a web page that says "press Enter" can't run the row the bar
    /// opened on (it may be a shell Quick Action). Clicking a row still works.
    var returnNeedsInteraction = false
    @Published private(set) var results: [CommandItem] = []
    @Published var selection = 0
    @Published private(set) var pendingConfirmation: String?
    /// Bumped whenever the bar opens, so the view can focus its field.
    @Published private(set) var focusRequest = 0

    var onClose: (() -> Void)?
    var onRun: ((CommandItem) -> Void)?

    private unowned let services: AppServices
    private let catalog = AppCatalog()
    private let defaults: UserDefaults
    static let maxResults = 9
    private static let recentsKey = "SkyDock.commandBarRecents"

    init(services: AppServices, defaults: UserDefaults = .standard) {
        self.services = services
        self.defaults = defaults
    }

    /// Fixed apps and a typed query, for the showcase renders (never this Mac's own app list).
    func loadDemo(query: String) {
        catalog.useDemo(["Calculator", "Notes", "Music", "Maps", "Photos", "Reminders", "System Settings", "Terminal"].map {
            AppCatalog.App(name: $0, path: $0 == "Terminal" ? "/System/Applications/Utilities/Terminal.app" : "/System/Applications/\($0).app",
                           keywords: [])
        })
        prepareToShow()
        self.query = query
    }

    // MARK: Lifecycle

    func prepareToShow() {
        query = ""
        returnNeedsInteraction = false
        pendingConfirmation = nil
        selection = 0
        rebuildCandidates()
        refreshResults()
        focusRequest += 1
        catalog.refreshIfNeeded { [weak self] in
            self?.rebuildCandidates()
            self?.refreshResults()
        }
    }

    /// Everything searchable, built once per opening (device lists and toggle states are read
    /// here, not on every keystroke).
    private var cachedCandidates: [CommandItem] = []

    private func rebuildCandidates() {
        cachedCandidates = skyDockCommands() + agentHubCommands() + systemCommands() + quickActions() + catalog.apps.map(appItem)
    }

    // MARK: Keyboard

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selection = (selection + delta + results.count) % results.count
        pendingConfirmation = nil
        returnNeedsInteraction = false
    }

    func activateSelection() {
        guard !returnNeedsInteraction, results.indices.contains(selection) else { return }
        activate(results[selection])
    }

    func activate(_ item: CommandItem) {
        if item.confirmation != nil, pendingConfirmation != item.id {
            pendingConfirmation = item.id
            return
        }
        pendingConfirmation = nil
        remember(item.id)
        onRun?(item)
    }

    // MARK: Results

    func refreshResults() {
        let text = query.trimmingCharacters(in: .whitespaces)
        var top: [CommandItem] = []
        var ranked: [(item: CommandItem, score: Int)] = []
        let recents = recentIDs()

        if !text.isEmpty {
            top += instantAnswers(for: text)
            for item in candidates() {
                guard var score = CommandBarRanking.score(query: text, title: item.title, keywords: item.keywords) else { continue }
                if let rank = recents.firstIndex(of: item.id) { score += 400 - rank * 20 }
                ranked.append((item, score))
            }
            if text.count >= 3 {
                // Literal matches only: the Clipboard tab's fuzzy search would put "n…o" in any
                // long snippet above the commands people are looking for. Newest first.
                let clips = services.clipboard.items.lazy
                    .filter { ($0.text ?? $0.preview).prefix(2_000).localizedCaseInsensitiveContains(text) }
                    .prefix(3)
                for (index, clip) in clips.enumerated() {
                    ranked.append((clipboardItem(clip), 600 - index))
                }
            }
            ranked.sort { $0.score > $1.score }
        } else {
            // Nothing typed: recently used first, then a few useful defaults.
            let all = candidates()
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let suggested = ["cmd.clipboard", "sys.text", "sys.color", "cmd.timer", "cmd.awake", "cmd.agents", "sys.lock"]
            var seen = Set<String>()
            for id in recents + suggested where seen.insert(id).inserted {
                if let item = byID[id] { ranked.append((item, 0)) }
            }
        }
        results = Array((top + ranked.map(\.item)).prefix(Self.maxResults))
        selection = results.isEmpty ? 0 : min(selection, results.count - 1)
        if !text.isEmpty { selection = 0 }
        if let pending = pendingConfirmation, !results.contains(where: { $0.id == pending }) { pendingConfirmation = nil }
    }

    /// Calculator, unit conversion, and commands with an argument ("timer 10m", "awake 2h").
    private func instantAnswers(for text: String) -> [CommandItem] {
        var items: [CommandItem] = []
        if let value = Calculator.evaluate(text) {
            let result = Calculator.format(value)
            items.append(CommandItem(id: "calc", title: "= " + result, subtitle: text, kind: "Copy",
                                     icon: .symbol("equal.circle.fill", .accentColor)) { [weak self] in
                self?.services.clipboard.copyText(result, announce: "Copied \(result)")
            })
        } else if let converted = UnitConversion.convert(text) {
            let result = converted.text
            items.append(CommandItem(id: "convert", title: result, subtitle: text, kind: "Copy",
                                     icon: .symbol("arrow.left.arrow.right.circle.fill", .accentColor)) { [weak self] in
                self?.services.clipboard.copyText(result, announce: "Copied \(result)")
            })
        }
        let words = text.split(separator: " ", maxSplits: 1).map(String.init)
        if words.count == 2 {
            let verb = words[0].lowercased(), argument = words[1]
            if ["timer", "t", "countdown"].contains(verb) {
                let parts = argument.split(separator: " ", maxSplits: 1).map(String.init)
                if let seconds = DurationParser.seconds(from: parts[0]), seconds > 0 {
                    let label = parts.count > 1 ? parts[1] : nil
                    items.append(CommandItem(id: "timer.arg", title: "Start a \(Format.duration(seconds)) timer" + (label.map { " “\($0)”" } ?? ""),
                                             kind: "Timer", icon: .symbol("timer", DockTab.timer.tint)) { [weak self] in
                        self?.services.timers.start(seconds: seconds, label: label)
                    })
                }
            } else if ["awake", "caffeinate", "wake"].contains(verb), let seconds = DurationParser.seconds(from: argument), seconds > 0 {
                let minutes = Int((seconds / 60).rounded(.up))
                items.append(CommandItem(id: "awake.arg", title: "Keep awake for \(Format.duration(seconds))", kind: "Keep Awake",
                                         icon: .symbol("cup.and.saucer.fill", DockTab.dev.tint)) { [weak self] in
                    self?.services.awake.start(minutes: minutes)
                })
            }
        }
        return items
    }

    private func candidates() -> [CommandItem] { cachedCandidates }

    private func skyDockCommands() -> [CommandItem] {
        let dock = services.dock
        var items: [CommandItem] = services.settings.prefs.visibleTabs.map { tab in
            CommandItem(id: "tab.\(tab.rawValue)", title: "Open \(tab.title)", kind: "SkyDock",
                        icon: .symbol(tab.symbolName, tab.tint), keywords: [tab.rawValue, tab.title]) {
                dock.expand(tab: tab, keyboard: true)
            }
        }
        let timers = services.timers, awake = services.awake
        items += [
            CommandItem(id: "cmd.clipboard", title: "Clipboard History", kind: "SkyDock",
                        icon: .symbol("doc.on.clipboard.fill", DockTab.clipboard.tint), keywords: ["paste", "history", "copy"]) {
                dock.expand(tab: .clipboard, keyboard: true)
            },
            CommandItem(id: "cmd.timer", title: timers.countdown == nil ? "Start a 25-minute Timer" : "Stop the Timer", kind: "Timer",
                        icon: .symbol("timer", DockTab.timer.tint), keywords: ["countdown", "focus"]) {
                timers.countdown == nil ? timers.start(seconds: 25 * 60, label: nil) : timers.stop()
            },
            CommandItem(id: "cmd.pomodoro", title: "Start Pomodoro", kind: "Timer", icon: .symbol("leaf.fill", DockTab.timer.tint),
                        keywords: ["focus", "break"]) { timers.startPomodoro() },
            CommandItem(id: "cmd.awake", title: awake.isActive ? "Stop Keeping Awake" : "Keep Awake", kind: "Keep Awake",
                        icon: .symbol("cup.and.saucer.fill", DockTab.dev.tint), keywords: ["caffeinate", "sleep", "awake"]) { awake.toggle() },
            CommandItem(id: "cmd.agents", title: "AI Agent Usage", subtitle: "Tokens, API value and plan limits", kind: "SkyDock",
                        icon: .symbol("sparkles", DockTab.agents.tint), keywords: ["claude", "codex", "tokens", "limits", "cost"]) {
                dock.expand(tab: .agents, keyboard: true)
            },
            CommandItem(id: "cmd.settings", title: "SkyDock Settings", kind: "SkyDock", icon: .symbol("gearshape.fill", .gray),
                        keywords: ["preferences", "options"]) { [weak self] in self?.services.openSettings() },
        ]
        return items
    }

    /// The Agent Hub, when it's on: a new chat, the Agents window, and each automation.
    private func agentHubCommands() -> [CommandItem] {
        guard services.settings.prefs.agentHubEnabled else { return [] }
        let hub = services.hub
        let tint = DockTab.agents.tint
        var items = [
            CommandItem(id: "hub.new", title: "New Agent Chat", subtitle: "Claude, GPT or Gemini, in a folder you choose",
                        kind: "Agents", icon: .symbol("square.and.pencil", tint),
                        keywords: ["claude", "gpt", "codex", "gemini", "antigravity", "ask", "chat", "agent"]) { hub.compose(with: []) },
            CommandItem(id: "hub.window", title: "Open Agents Window", kind: "Agents", icon: .symbol("macwindow", tint),
                        keywords: ["chats", "automations", "agents"]) { hub.openChat(nil) },
        ]
        for automation in hub.automations {
            let name = automation.automation.name
            items.append(CommandItem(id: "hub.automation.\(automation.id)",
                                     title: automation.isRunning ? "Stop “\(name)”" : "Run “\(name)”",
                                     subtitle: HubFormat.triggerSummary(automation), kind: "Automation",
                                     icon: .symbol(automation.isRunning ? "stop.circle.fill" : "play.circle.fill", tint),
                                     keywords: ["automation", "run", name]) {
                if automation.isRunning, let runID = automation.activeRunID {
                    hub.cancelRun(runID)
                } else {
                    hub.runAutomation(automation)
                }
            })
        }
        return items
    }

    private func systemCommands() -> [CommandItem] {
        let actions = services.systemActions
        var items: [CommandItem] = [
            CommandItem(id: "sys.text", title: "Copy Text from Screen", subtitle: "Select an area; the text is read on this Mac",
                        kind: "Screen", icon: .symbol("text.viewfinder", .teal), keywords: ["ocr", "recognize", "capture"]) {
                actions.readFromScreen(.text)
            },
            CommandItem(id: "sys.qr", title: "Scan QR Code on Screen", kind: "Screen", icon: .symbol("qrcode.viewfinder", .teal),
                        keywords: ["barcode", "qr"]) { actions.readFromScreen(.qrCode) },
            CommandItem(id: "sys.color", title: "Pick a Color", subtitle: "Copies the hex value", kind: "Screen",
                        icon: .symbol("eyedropper.halffull", .purple), keywords: ["eyedropper", "picker", "hex"]) { actions.pickColor() },
            CommandItem(id: "sys.lock", title: "Lock Screen", kind: "System", icon: .symbol("lock.fill", .gray)) { actions.lockScreen() },
            CommandItem(id: "sys.displaysleep", title: "Sleep Displays", kind: "System", icon: .symbol("moon.zzz.fill", .indigo),
                        keywords: ["screen off"]) { actions.sleepDisplays() },
            CommandItem(id: "sys.dark", title: "Toggle Dark Mode", kind: "System", icon: .symbol("circle.lefthalf.filled", .gray),
                        keywords: ["appearance", "light", "theme"]) { actions.toggleDarkMode() },
            CommandItem(id: "sys.trash", title: "Empty Trash", kind: "System", icon: .symbol("trash.fill", .red),
                        confirmation: "Press ↩ again to empty the Trash") { actions.emptyTrash() },
            CommandItem(id: "sys.eject", title: "Eject All Disks", kind: "System", icon: .symbol("eject.fill", .gray),
                        keywords: ["unmount", "usb", "dmg"]) { actions.ejectAll() },
            CommandItem(id: "sys.desktop", title: actions.desktopIconsHidden ? "Show Desktop Icons" : "Hide Desktop Icons", kind: "System",
                        icon: .symbol("menubar.dock.rectangle", .gray), keywords: ["clean desktop", "presentation"]) { actions.toggleDesktopIcons() },
            CommandItem(id: "sys.hidden", title: actions.hiddenFilesShown ? "Hide Hidden Files" : "Show Hidden Files", kind: "Finder",
                        icon: .symbol("eye", .gray), keywords: ["dotfiles", "finder"]) { actions.toggleHiddenFiles() },
            CommandItem(id: "sys.quitothers", title: "Quit Other Apps", subtitle: "Keeps the app in front", kind: "System",
                        icon: .symbol("xmark.app", .red), keywords: ["close all"],
                        confirmation: "Press ↩ again to quit the other apps") { actions.quitApps(keepFrontmost: true) },
            CommandItem(id: "sys.quitall", title: "Quit All Apps", kind: "System", icon: .symbol("xmark.app.fill", .red),
                        keywords: ["close all"], confirmation: "Press ↩ again to quit every app") { actions.quitApps(keepFrontmost: false) },
            CommandItem(id: "sys.mic", title: SystemActions.isMicrophoneMuted() ? "Unmute Microphone" : "Mute Microphone", kind: "Sound",
                        icon: .symbol("mic.slash.fill", .orange), keywords: ["microphone", "mute", "zoom"]) { actions.toggleMicrophone() },
        ]
        let current = SystemActions.defaultDevice(input: false)
        for device in SystemActions.outputDevices() where device.id != current {
            items.append(CommandItem(id: "audio.\(device.name)", title: "Play Sound Through \(device.name)", kind: "Sound",
                                     icon: .symbol("hifispeaker.fill", .accentColor), keywords: ["output", "speaker", "headphones", "audio"]) {
                actions.setOutput(device)
            })
        }
        return items
    }

    private func quickActions() -> [CommandItem] {
        services.settings.prefs.quickActions.map { action in
            CommandItem(id: "qa.\(action.id.uuidString)", title: action.title, subtitle: action.kind.title, kind: "Quick Action",
                        icon: .symbol(action.symbol, DockTab.actions.tint), keywords: [action.value]) { [weak self] in
                self?.services.quickActions.perform(action)
            }
        }
    }

    private func appItem(_ app: AppCatalog.App) -> CommandItem {
        CommandItem(id: "app.\(app.path)", title: app.name, kind: "Application", icon: .app(path: app.path), keywords: app.keywords) {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func clipboardItem(_ clip: ClipboardItem) -> CommandItem {
        let canPaste = AXIsProcessTrusted()
        return CommandItem(id: "clip.\(clip.id)", title: clip.preview, subtitle: canPaste ? "↩ pastes into the app in front" : "↩ copies",
                           kind: "Clipboard", icon: .symbol(clip.symbol, .secondary)) { [weak self] in
            self?.services.clipboard.copy(clip)
            if canPaste { ClipboardService.simulatePaste() }
        }
    }

    // MARK: Recents

    private func recentIDs() -> [String] {
        defaults.stringArray(forKey: Self.recentsKey) ?? []
    }

    private func remember(_ id: String) {
        // Typed answers (sums, conversions, clipboard text) are not worth remembering.
        guard !id.hasPrefix("clip."), !["calc", "convert", "timer.arg", "awake.arg"].contains(id) else { return }
        var ids = recentIDs().filter { $0 != id }
        ids.insert(id, at: 0)
        defaults.set(Array(ids.prefix(12)), forKey: Self.recentsKey)
    }
}

/// Applications installed on this Mac, listed once in the background and refreshed at most
/// every few minutes when the Command Bar opens.
final class AppCatalog {
    struct App {
        let name: String
        let path: String
        let keywords: [String]
    }

    private(set) var apps: [App] = []
    private var loadedAt: Date?
    private var loading = false

    func useDemo(_ apps: [App]) {
        self.apps = apps
        loadedAt = .distantFuture
    }

    func refreshIfNeeded(completion: @escaping () -> Void) {
        guard !loading, Date().timeIntervalSince(loadedAt ?? .distantPast) > 300 else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = Self.scan()
            DispatchQueue.main.async {
                self?.apps = found
                self?.loadedAt = Date()
                self?.loading = false
                completion()
            }
        }
    }

    static func scan() -> [App] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let roots = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications",
                     "/System/Library/CoreServices/Applications"]
        var seen = Set<String>()
        var apps: [App] = []
        func visit(_ directory: String, depth: Int) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
            for name in names where !name.hasPrefix(".") {
                let path = directory + "/" + name
                if name.hasSuffix(".app") {
                    let fileName = String(name.dropLast(4))
                    guard seen.insert(fileName.lowercased()).inserted else { continue }
                    var display = FileManager.default.displayName(atPath: path)
                    if display.hasSuffix(".app") { display.removeLast(4) }
                    apps.append(App(name: display, path: path, keywords: display == fileName ? [] : [fileName]))
                } else if depth > 0 {
                    var isDirectory: ObjCBool = false
                    if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                        visit(path, depth: depth - 1)
                    }
                }
            }
        }
        for root in roots { visit(root, depth: 1) }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
