import AppKit
import Combine
import SwiftUI
import SkyDockKit

/// Owns every long-lived object of the app and the wiring between them.
final class AppServices: ObservableObject {
    let settings: SettingsStore
    let activities = ActivityCenter()
    let dock: DockController

    let nowPlaying: NowPlayingService
    let clipboard: ClipboardService
    let shelf: ShelfStore
    let downloads: DownloadsWatcher
    let calendar: CalendarService
    let timers: TimerService
    let system = SystemMonitor()
    let battery: BatteryMonitor
    let ports: PortsService
    let ssh = SSHService()
    let awake: KeepAwakeService
    /// Coding agents running in a terminal, reported by the hooks turned on in Settings.
    let agents: AgentService
    /// Chats, approvals and automations from SkyDock's agent service.
    let hub: AgentHub
    let usage: UsageService
    let hud: HUDService
    let camera = CameraService()
    let quickActions: QuickActionsService
    let notes: NotesStore
    let permissions = PermissionsCenter()
    let updates = UpdateChecker()
    let hotkeys = HotkeyManager()
    let uninstaller = UninstallService()
    let systemActions: SystemActions
    let systemAlerts: SystemAlerts

    lazy var router = CommandRouter(services: self)
    lazy var commandBar = CommandBarController(services: self)
    lazy var hubWindow = HubWindowController(services: self)
    lazy var quickAsk = QuickAskController(services: self)
    private(set) var coordinator: ScreenCoordinator?
    private var ipcServer: UnixSocketServer?
    private var cancellables = Set<AnyCancellable>()
    private var updateTimer: Timer?

    /// Number of menus currently tracking (open menus keep the island from collapsing).
    private(set) var menuTrackingDepth = 0

    var openSettingsHandler: ((SettingsSection?, FeatureArea?) -> Void)?
    var showOnboardingHandler: (() -> Void)?

    init(settings: SettingsStore = SettingsStore()) {
        self.settings = settings
        dock = DockController(settings: settings)
        notes = NotesStore(activities: activities)
        nowPlaying = NowPlayingService(activities: activities, settings: settings)
        clipboard = ClipboardService(settings: settings, activities: activities)
        shelf = ShelfStore(activities: activities, settings: settings)
        downloads = DownloadsWatcher(activities: activities, settings: settings, shelf: shelf)
        calendar = CalendarService(activities: activities, settings: settings)
        timers = TimerService(activities: activities, settings: settings)
        battery = BatteryMonitor(activities: activities, settings: settings)
        ports = PortsService(activities: activities, settings: settings)
        awake = KeepAwakeService(activities: activities, settings: settings)
        agents = AgentService(activities: activities, settings: settings)
        hub = AgentHub(activities: activities, settings: settings)
        usage = UsageService(settings: settings, activities: activities)
        systemActions = SystemActions(activities: activities, settings: settings, permissions: permissions)
        systemAlerts = SystemAlerts(activities: activities, settings: settings)
        hud = HUDService(activities: activities, settings: settings)
        quickActions = QuickActionsService(activities: activities, settings: settings)
        applyActivitySettings(settings.prefs)
        activities.actionHandler = { [weak self] action in self?.perform(action) }
        agents.onTurnFinished = { [weak usage] in usage?.agentFinishedTurn() }
        hub.onTurnFinished = { [weak usage] in usage?.agentFinishedTurn() }
        hub.openChatHandler = { [weak self] id in self?.hubWindow.showChat(id) }
        hub.composeHandler = { [weak self] urls in self?.hubWindow.compose(urls) }
        hub.attachHandler = { [weak self] id, urls in self?.hubWindow.attach(urls, to: id) }
        hub.openAutomationsHandler = { [weak self] id in self?.hubWindow.showAutomation(id) }
        hub.onAutomationsChanged = { [weak self] items in self?.registerAutomationHotkeys(items) }
        // Uninstalling stops the agent service; the hub must not reconnect and start it again.
        uninstaller.willStart = { [weak self] in
            self?.hub.stop(stopService: false)
            self?.hotkeys.registerAutomations([])
        }
    }

    /// Starts all background services and the notch windows.
    func start() {
        if NowPlayingService.isWanted(settings.prefs) { nowPlaying.start() }
        clipboard.start()
        downloads.start()
        calendar.start()
        battery.start()
        ports.start()
        agents.start()
        if settings.prefs.agentHubEnabled { hub.start() }
        hud.start()
        systemAlerts.start()
        ssh.reload()
        permissions.clearLeftoversAfterUpdate()
        permissions.refresh()
        DispatchQueue.global(qos: .utility).async { CLIInstaller.repairStaleLinks() }

        let coordinator = ScreenCoordinator(services: self)
        self.coordinator = coordinator
        coordinator.start()

        startIPC()
        observeSettings()
        // Granting Accessibility later (in System Settings) starts the HUD key tap right away.
        permissions.$granted
            .map { $0[.accessibility] ?? false }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.hud.settingsChanged() }
            .store(in: &cancellables)
        observeMenus()

        hotkeys.handler = { [weak self] action in
            guard let self else { return }
            switch action {
            case .toggle: self.dock.toggle(keyboard: true)
            case .clipboard: self.dock.toggle(tab: .clipboard, keyboard: true)
            case .commandBar: self.showCommandBar()
            case .plainPaste: self.clipboard.pasteAsPlainText()
            case .allowOnce: self.hub.respondToFront(.allowOnce)
            case .allowSession: self.hub.respondToFront(.allowSession)
            case .deny: self.hub.respondToFront(.deny)
            case .quickAsk: self.showQuickAsk()
            }
        }
        hotkeys.automationHandler = { [weak self] id in
            guard let self, let item = self.hub.automations.first(where: { $0.id == id }) else { return }
            self.hub.runAutomation(item, trigger: "hotkey")
        }
        registerHotkeys(settings.prefs)
        // The approval card's shortcuts exist only while the card is on screen.
        activities.$approvalVisible
            .removeDuplicates()
            .sink { [weak self] _ in self?.updateApprovalHotkeys() }
            .store(in: &cancellables)

        updates.checkIfDue(enabled: settings.prefs.checkForUpdates)
        let timer = Timer(timeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.updates.checkIfDue(enabled: self.settings.prefs.checkForUpdates)
        }
        RunLoop.main.add(timer, forMode: .common)
        updateTimer = timer
        Log.app.info("SkyDock \(SkyDockInfo.version, privacy: .public) started")
    }

    func shutdown() {
        ipcServer?.stop()
        coordinator?.stop()
        nowPlaying.stop()
        // While uninstalling or erasing, write nothing back: the cleanup deletes it all anyway.
        let saving = !uninstaller.isRemoving
        clipboard.stop(saving: saving)
        if saving {
            notes.saveNow()
            settings.saveNow()
        }
        awake.stop(silently: true)
        downloads.stop()
    }

    // MARK: Wiring

    /// Serves the `skydock` CLI, shell integration and agent hooks. Requests are decoded on
    /// the server's queue and handled on the main thread, where all app state lives.
    private func startIPC() {
        let server = UnixSocketServer(path: IPC.socketPath()) { [weak self] request in
            var response = IPCResponse.failure("SkyDock is shutting down")
            DispatchQueue.main.sync {
                guard let self else { return }
                response = self.router.handle(request)
            }
            return response
        }
        do {
            try server.start()
            ipcServer = server
            Log.ipc.info("Listening on \(server.path, privacy: .public)")
        } catch {
            Log.ipc.error("IPC server failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func observeSettings() {
        settings.$prefs
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .scan((Preferences?.none, Preferences?.none)) { ($0.1, $1) }
            .sink { [weak self] pair in
                guard let self, let new = pair.1 else { return }
                self.settingsChanged(from: pair.0 ?? new, to: new)
            }
            .store(in: &cancellables)
    }

    private func settingsChanged(from old: Preferences, to new: Preferences) {
        applyActivitySettings(new)
        if old.toggleHotkey != new.toggleHotkey || old.toggleHotkeyEnabled != new.toggleHotkeyEnabled
            || old.clipboardHotkey != new.clipboardHotkey || old.clipboardHotkeyEnabled != new.clipboardHotkeyEnabled
            || old.commandBarHotkey != new.commandBarHotkey || old.commandBarHotkeyEnabled != new.commandBarHotkeyEnabled
            || old.plainPasteHotkey != new.plainPasteHotkey || old.plainPasteHotkeyEnabled != new.plainPasteHotkeyEnabled
            || old.quickAskHotkey != new.quickAskHotkey || old.quickAskHotkeyEnabled != new.quickAskHotkeyEnabled
            || old.agentHubEnabled != new.agentHubEnabled {
            registerHotkeys(new)
        }
        if old.replaceSystemHUD != new.replaceSystemHUD || old.showVolumeHUD != new.showVolumeHUD
            || old.showBrightnessHUD != new.showBrightnessHUD {
            hud.settingsChanged()
        }
        if old.showSystemPorts != new.showSystemPorts || old.notifyNewDevServers != new.notifyNewDevServers
            || old.isActivityEnabled(.devServer) != new.isActivityEnabled(.devServer) {
            ports.settingsChanged()
        }
        if old.clipboardEnabled != new.clipboardEnabled || old.clipboardAutoClearMinutes != new.clipboardAutoClearMinutes {
            clipboard.updateRunning()
        }
        if ClipboardRetention(preferences: old) != ClipboardRetention(preferences: new) {
            clipboard.applyLimits()
        }
        if NowPlayingService.isWanted(old) != NowPlayingService.isWanted(new) {
            NowPlayingService.isWanted(new) ? nowPlaying.start() : nowPlaying.stop()
        }
        if old.watchDownloads != new.watchDownloads {
            new.watchDownloads ? downloads.start() : downloads.stop()
        }
        if old.agentUsageEnabled != new.agentUsageEnabled {
            usage.settingsChanged()
        }
        if old.agentHubEnabled != new.agentHubEnabled {
            if new.agentHubEnabled {
                hub.start()
            } else {
                hub.stop(stopService: true)
                hotkeys.registerAutomations([])
            }
        }
        if old.permissionHotkeysEnabled != new.permissionHotkeysEnabled || old.agentHubEnabled != new.agentHubEnabled {
            updateApprovalHotkeys()
        }
        hub.settingsChanged()
        if old.meetingLeadMinutes != new.meetingLeadMinutes {
            calendar.reload()
        }
        if !new.visibleTabs.contains(dock.selectedTab), let first = new.visibleTabs.first {
            dock.select(first)
        }
    }

    private func applyActivitySettings(_ prefs: Preferences) {
        activities.isEnabled = { [weak self] kind in
            self?.settings.prefs.isActivityEnabled(kind) ?? true
        }
        activities.bannerDurationScale = max(0.25, prefs.bannerDuration / 4)
    }

    private func registerHotkeys(_ prefs: Preferences) {
        hotkeys.register(.toggle, combo: prefs.toggleHotkeyEnabled ? prefs.toggleHotkey : nil)
        hotkeys.register(.clipboard, combo: prefs.clipboardHotkeyEnabled ? prefs.clipboardHotkey : nil)
        hotkeys.register(.commandBar, combo: prefs.commandBarHotkeyEnabled ? prefs.commandBarHotkey : nil)
        hotkeys.register(.plainPaste, combo: prefs.plainPasteHotkeyEnabled ? prefs.plainPasteHotkey : nil)
        // Quick Ask answers through the agent service's gateway: only while Agents is on.
        hotkeys.register(.quickAsk, combo: prefs.agentHubEnabled && prefs.quickAskHotkeyEnabled ? prefs.quickAskHotkey : nil)
    }

    private func updateApprovalHotkeys() {
        let prefs = settings.prefs
        let live = prefs.agentHubEnabled && prefs.permissionHotkeysEnabled && activities.approvalVisible
        let returnKey: UInt32 = 36, deleteKey: UInt32 = 51
        hotkeys.register(.allowOnce, combo: live ? KeyCombo(keyCode: returnKey, modifiers: KeyCombo.command) : nil)
        hotkeys.register(.allowSession, combo: live ? KeyCombo(keyCode: returnKey, modifiers: KeyCombo.command | KeyCombo.shift) : nil)
        hotkeys.register(.deny, combo: live ? KeyCombo(keyCode: deleteKey, modifiers: KeyCombo.command) : nil)
    }

    /// Automations with a keyboard-shortcut trigger.
    private func registerAutomationHotkeys(_ items: [HubAutomation]) {
        guard settings.prefs.agentHubEnabled else {
            hotkeys.registerAutomations([])
            return
        }
        let shortcuts = items.compactMap { item -> (automationID: String, combo: KeyCombo)? in
            let automation = item.automation
            guard automation.enabled, automation.trigger == .hotkey,
                  let code = automation.triggerConfig["keyCode"]?.intValue,
                  let modifiers = automation.triggerConfig["modifiers"]?.intValue else { return nil }
            return (automation.id, KeyCombo(keyCode: UInt32(code), modifiers: UInt32(modifiers)))
        }
        hotkeys.registerAutomations(shortcuts)
    }

    /// Opens the Command Bar (closing the island first, so the two never compete for keys).
    /// Pressing the shortcut again closes it.
    func showCommandBar(query: String? = nil, fromLink: Bool = false) {
        if commandBar.isVisible && query == nil {
            commandBar.hide()
            return
        }
        dock.collapse()
        commandBar.show(query: query, fromLink: fromLink)
    }

    /// Opens Quick Ask under the notch; pressing the shortcut again closes it.
    func showQuickAsk() {
        guard settings.prefs.agentHubEnabled else { return }
        if quickAsk.isVisible {
            quickAsk.hide()
            return
        }
        if commandBar.isVisible { commandBar.hide() }
        dock.collapse()
        quickAsk.show()
    }

    private func observeMenus() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.menuTrackingDepth += 1
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.menuTrackingDepth = max(0, self.menuTrackingDepth - 1)
            if self.menuTrackingDepth == 0 {
                self.coordinator?.controller(for: self.dock.expandedScreen)?.scheduleCollapseIfNeeded()
            }
        }
    }

    // MARK: Actions

    func perform(_ action: BannerAction) {
        switch action {
        case .openURL(let url):
            NSWorkspace.shared.open(url)
        case .openTab(let tab):
            dock.expand(tab: tab)
        case .revealFile(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .addToShelf(let url):
            shelf.add([url])
        case .custom(let name):
            switch name {
            case "timer.snooze": timers.snooze()
            case ClipboardService.undoClearAction: clipboard.undoClear()
            case ShelfStore.undoClearAction: shelf.undoClear()
            case "awake.stop": awake.stop()
            case "media.open": nowPlaying.openPlayerApp()
            case _ where name.hasPrefix("hub.view:"):
                hubWindow.showChat(String(name.dropFirst("hub.view:".count)))
            case _ where name.hasPrefix("activate:"):
                let bundleID = String(name.dropFirst("activate:".count))
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                    app.activate(options: [])
                }
            default: Log.app.debug("Unknown banner action \(name, privacy: .public)")
            }
        }
    }

    func openSettings(_ section: SettingsSection? = nil) {
        dock.collapse()
        openSettingsHandler?(section, nil)
    }

    /// Opens Settings → Features at a feature's options.
    func openSettings(feature: FeatureArea) {
        dock.collapse()
        openSettingsHandler?(.features, feature)
    }

    /// Shows the uninstall (or erase) confirmation in Settings → Privacy & Data. Nothing is removed
    /// until the person confirms there.
    func requestUninstall(_ mode: UninstallService.Mode) {
        uninstaller.pendingRequest = mode
        openSettings(.privacy)
    }

    func showOnboarding() {
        dock.collapse()
        showOnboardingHandler?()
    }
}
