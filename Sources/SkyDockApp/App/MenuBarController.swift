import AppKit
import Combine
import SkyDockKit

/// Optional menu bar icon with quick access to tabs, keep-awake, timers and settings, and the
/// LLM gateway's last 24 hours next to it.
final class MenuBarController: NSObject, NSMenuDelegate {
    private let services: AppServices
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()
    /// The gateway's last 24 hours, while the Agent Hub runs and the counter is on.
    private var gatewayUsage: GatewayUsageReport?
    private var usageTimer: Timer?

    init(services: AppServices) {
        self.services = services
        super.init()
        services.settings.$prefs
            .map(\.showMenuBarIcon)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] show in self?.setVisible(show) }
            .store(in: &cancellables)
        services.awake.$isActive
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &cancellables)
        // The counter follows each request (a few seconds later, not on every one) and, since
        // the 24 hours slide, a timer.
        services.hub.$gatewayActivity
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.loadGatewayUsage() }
            .store(in: &cancellables)
        services.hub.$connection
            .map { $0 == .connected }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.loadGatewayUsage() }
            .store(in: &cancellables)
        services.settings.$prefs
            .map { [$0.gatewayUsageInMenuBar, $0.agentHubEnabled, $0.showMenuBarIcon] }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.loadGatewayUsage() }
            .store(in: &cancellables)
        usageTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.loadGatewayUsage() }
    }

    deinit { usageTimer?.invalidate() }

    private var showsGatewayUsage: Bool {
        let prefs = services.settings.prefs
        return prefs.showMenuBarIcon && prefs.agentHubEnabled && prefs.gatewayUsageInMenuBar && services.hub.isConnected
    }

    private func loadGatewayUsage() {
        guard showsGatewayUsage else {
            if gatewayUsage != nil {
                gatewayUsage = nil
                updateIcon()
            }
            return
        }
        services.hub.call(DaemonMethod.gatewayUsage, ["window": .string(GatewayUsageWindow.day.rawValue)]) { [weak self] result in
            guard let self else { return }
            if case let .success(value) = result, let report = try? value["report"]?.decode(GatewayUsageReport.self) {
                self.gatewayUsage = report
            } else {
                self.gatewayUsage = nil
            }
            self.updateIcon()
        }
    }

    private func setVisible(_ visible: Bool) {
        if visible, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.toolTip = "SkyDock"
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            statusItem = item
            updateIcon()
        } else if !visible, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        if services.awake.isActive,
           let cup = NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: "SkyDock, keeping your Mac awake") {
            cup.isTemplate = true
            button.image = cup
            button.toolTip = "SkyDock — keeping your Mac awake"
        } else {
            button.image = BrandGlyph.templateImage()
            button.toolTip = "SkyDock"
        }
        // A few characters: what the gateway cost in the last 24 hours, else how many requests.
        if showsGatewayUsage, let usage = gatewayUsage, let text = usage.menuBarText {
            button.attributedTitle = NSAttributedString(string: " " + text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium),
            ])
            button.imagePosition = .imageLeading
            button.toolTip = (button.toolTip ?? "SkyDock") + " — LLM gateway, last 24 hours: " + GatewayUsageReport.line(usage.total)
            button.setAccessibilityValue("LLM gateway, last 24 hours: " + GatewayUsageReport.line(usage.total))
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
            button.setAccessibilityValue(nil)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let prefs = services.settings.prefs

        let open = item("Open SkyDock", #selector(openIsland))
        if prefs.toggleHotkeyEnabled { open.toolTip = prefs.toggleHotkey.displayString }
        menu.addItem(open)
        let bar = item("Command Bar", #selector(openCommandBar))
        if prefs.commandBarHotkeyEnabled { bar.toolTip = prefs.commandBarHotkey.displayString }
        menu.addItem(bar)

        let tabsItem = NSMenuItem(title: "Go To", action: nil, keyEquivalent: "")
        let tabs = NSMenu()
        for (index, tab) in prefs.visibleTabs.enumerated() {
            let entry = item(tab.title, #selector(openTab(_:)))
            entry.representedObject = tab.rawValue
            entry.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: nil)
            if index < 9 { entry.keyEquivalent = "\(index + 1)" }
            tabs.addItem(entry)
        }
        tabsItem.submenu = tabs
        menu.addItem(tabsItem)
        menu.addItem(.separator())

        let awake = NSMenuItem(title: "Keep Awake", action: nil, keyEquivalent: "")
        let awakeMenu = NSMenu()
        let toggle = item(services.awake.isActive ? "Turn Off" : "Indefinitely", #selector(toggleAwake))
        awakeMenu.addItem(toggle)
        for minutes in [30, 60, 120, 240] {
            let entry = item(minutes < 60 ? "For \(minutes) minutes" : "For \(minutes / 60) hour\(minutes == 60 ? "" : "s")", #selector(awakeFor(_:)))
            entry.representedObject = minutes
            awakeMenu.addItem(entry)
        }
        awake.submenu = awakeMenu
        awake.state = services.awake.isActive ? .on : .off
        menu.addItem(awake)

        let timer = NSMenuItem(title: "Timer", action: nil, keyEquivalent: "")
        let timerMenu = NSMenu()
        if services.timers.countdown != nil {
            timerMenu.addItem(item("Pause / Resume", #selector(pauseTimer)))
            timerMenu.addItem(item("Stop Timer", #selector(stopTimer)))
            timerMenu.addItem(.separator())
        }
        for minutes in prefs.timerPresets.prefix(6) {
            let entry = item(minutes >= 60 && minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes) min", #selector(startTimer(_:)))
            entry.representedObject = minutes
            timerMenu.addItem(entry)
        }
        timerMenu.addItem(.separator())
        timerMenu.addItem(item("Start Pomodoro", #selector(startPomodoro)))
        timer.submenu = timerMenu
        menu.addItem(timer)
        menu.addItem(.separator())

        if prefs.agentHubEnabled, let usage = gatewayUsage, usage.total.requests > 0 {
            let entry = item("Gateway, 24 h: " + GatewayUsageReport.line(usage.total), #selector(openGatewaySettings))
            entry.toolTip = GatewayUsageReport.speed(usage.total)
            entry.image = NSImage(systemSymbolName: "chart.bar", accessibilityDescription: nil)
            menu.addItem(entry)
            menu.addItem(.separator())
        }

        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        let update = item(services.updates.updateAvailable ? "Update Available…" : "Check for Updates…", #selector(checkUpdates))
        menu.addItem(update)
        menu.addItem(item("Welcome Tour", #selector(showTour)))
        menu.addItem(.separator())
        menu.addItem(item("Quit SkyDock", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openCommandBar() {
        // After the menu closes, so the bar can take the keyboard.
        DispatchQueue.main.async { [weak self] in self?.services.showCommandBar() }
    }

    @objc private func openIsland() { services.dock.expand(keyboard: true) }

    @objc private func openTab(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tab = DockTab(rawValue: raw) else { return }
        services.dock.expand(tab: tab, keyboard: true)
    }

    @objc private func toggleAwake() { services.awake.toggle() }

    @objc private func awakeFor(_ sender: NSMenuItem) {
        guard let minutes = sender.representedObject as? Int else { return }
        services.awake.start(minutes: minutes)
    }

    @objc private func startTimer(_ sender: NSMenuItem) {
        guard let minutes = sender.representedObject as? Int else { return }
        services.timers.start(seconds: TimeInterval(minutes * 60), label: nil)
    }

    @objc private func pauseTimer() { services.timers.togglePause() }
    @objc private func stopTimer() { services.timers.stop() }
    @objc private func startPomodoro() { services.timers.startPomodoro() }
    @objc private func openSettings() { services.openSettings() }
    @objc private func openGatewaySettings() { services.openSettings(.gateway) }
    @objc private func showTour() { services.showOnboarding() }

    @objc private func checkUpdates() {
        if services.updates.updateAvailable, let url = services.updates.releaseURL {
            NSWorkspace.shared.open(url)
            return
        }
        services.updates.check(userInitiated: true) { [weak self] outcome in
            guard let self else { return }
            let status = self.services.updates.status ?? ""
            let banner: Banner
            switch outcome {
            case .updateAvailable:
                banner = Banner(key: "update", leading: .symbol("arrow.down.circle.fill", .brandSky),
                                title: "Update available", body: status, duration: 5,
                                actionTitle: "Download", action: self.services.updates.releaseURL.map { .openURL($0) })
            case .upToDate:
                banner = Banner(key: "update", leading: .symbol("checkmark.circle.fill", .success),
                                title: "SkyDock is up to date", body: status, style: .success, duration: 5)
            case .failed:
                // Errors always show, even with the Notifications activity turned off.
                banner = Banner(key: "update", leading: .symbol("wifi.exclamationmark", .warning),
                                title: "Couldn't check for updates", body: status, style: .error, duration: 5)
            }
            self.services.activities.post(banner)
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
