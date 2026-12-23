import AppKit
import SkyDockKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var services: AppServices?
    private var menuBar: MenuBarController?
    private var settingsWindow: SettingsWindowController?
    private var onboardingWindow: OnboardingWindowController?
    private var pendingURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Single instance: if another SkyDock already answers on the socket, hand it our
        // request (open the island) and quit.
        if let response = try? UnixSocket.send(IPCRequest(command: IPCCommand.ping), to: IPC.socketPath(), timeout: 0.5),
           response.ok {
            _ = try? UnixSocket.send(IPCRequest(command: IPCCommand.open), to: IPC.socketPath(), timeout: 0.5)
            Log.app.info("Another instance is running; exiting")
            exit(0)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        let services = AppServices()
        self.services = services
        services.openSettingsHandler = { [weak self] section, feature in self?.showSettings(section, feature: feature) }
        services.showOnboardingHandler = { [weak self] in self?.showOnboarding() }
        services.start()
        menuBar = MenuBarController(services: services)

        if !services.settings.prefs.onboardingCompleted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.showOnboarding() }
        }
        if !pendingURLs.isEmpty {
            handle(urls: pendingURLs)
            pendingURLs.removeAll()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        services?.shutdown()
    }

    /// Re-opening the app from Finder/Spotlight while it runs shows Settings (there's no Dock icon).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: URLs & files

    /// `skydock://…` URLs and files dropped on the app icon (added to the shelf).
    func application(_ application: NSApplication, open urls: [URL]) {
        guard services != nil else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        handle(urls: urls)
    }

    private func handle(urls: [URL]) {
        guard let services else { return }
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty {
            services.shelf.add(files)
            services.dock.expand(tab: .shelf)
        }
        for url in urls where url.scheme?.lowercased() == "skydock" {
            guard let request = URLCommand.request(from: url) else {
                Log.ipc.error("Unrecognized URL \(url.absoluteString, privacy: .public)")
                continue
            }
            let response = services.router.handle(request)
            if !response.ok {
                Log.ipc.error("URL command failed: \(response.message ?? "", privacy: .public)")
            }
        }
    }

    // MARK: Windows

    private func showSettings(_ section: SettingsSection? = nil, feature: FeatureArea? = nil) {
        guard let services else { return }
        if settingsWindow == nil { settingsWindow = SettingsWindowController(services: services) }
        settingsWindow?.show(section: section, feature: feature)
    }

    private func showOnboarding() {
        guard let services else { return }
        if onboardingWindow == nil {
            onboardingWindow = OnboardingWindowController(services: services) { [weak self] completedTour in
                services.settings.prefs.onboardingCompleted = true
                services.settings.saveNow()
                self?.onboardingWindow = nil
                // Show off the island when the tour ends with its Done button.
                if completedTour {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { services.dock.expand(tab: .home) }
                }
            }
        }
        onboardingWindow?.show()
    }

    /// Accessory apps still need a main menu for standard editing shortcuts (⌘C/⌘V/⌘A) in
    /// text fields of Settings and the island.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About SkyDock", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit SkyDock", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }
}
