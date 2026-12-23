import AppKit
import SwiftUI
import SkyDockKit

/// Renders the island in every state with demo data to PNG files. Used in CI to audit the
/// UI visually on both architectures without a person in front of the machine.
///
/// `showcase` adds every kind of live activity (HUD, charging, meetings, downloads, scripts…)
/// and renders island scenes on a 16:9 canvas: the images in docs/ and the README demo video
/// are made from them (scripts/docs/make-media.py).
enum SnapshotRenderer {
    /// One island state to render.
    private struct Scenario {
        let name: String
        let geometry: NotchGeometry
        /// The pointer is over the island, which shows the current activity's details.
        var hovering = false
        /// Files are being dragged over the island.
        var dropTargeted = false
        let setup: () -> Void

        init(_ name: String, _ geometry: NotchGeometry, hovering: Bool = false, dropTargeted: Bool = false,
             _ setup: @escaping () -> Void) {
            self.name = name
            self.geometry = geometry
            self.hovering = hovering
            self.dropTargeted = dropTargeted
            self.setup = setup
        }
    }

    static func run(outputDirectory: String, showcase: Bool = false) {
        // The services below load and save their files as they do in the app (rendering the
        // Notes tab saves its demo note). Keep them in a scratch folder, so a render never reads
        // or overwrites anyone's clipboard history, notes or shelf.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("SkyDock-snapshots-\(UUID().uuidString)", isDirectory: true)
        AppPaths.rootOverride = scratch
        guard AppPaths.supportDirectory.standardizedFileURL.path == scratch.standardizedFileURL.path else {
            FileHandle.standardError.write(Data("Refusing to render: SkyDock's data folder was already in use.\n".utf8))
            exit(1)
        }
        defer { try? FileManager.default.removeItem(at: scratch) }

        let directory = URL(fileURLWithPath: (outputDirectory as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        useRepositoryIconIfUnbundled()
        MenuPickerRendering.standIn = true   // AppKit pop-up buttons draw blank offscreen
        LiquidGlass.isSuppressed = true      // so does glass, which the window server draws
        AgentAppIcons.isEnabled = false  // docs show SkyDock's symbols, never other companies' logos

        // Isolated settings so rendering never touches the user's preferences.
        let defaults = UserDefaults(suiteName: "app.skydock.snapshots") ?? .standard
        defaults.removePersistentDomain(forName: "app.skydock.snapshots")
        let settings = SettingsStore(defaults: defaults)
        settings.prefs.onboardingCompleted = true
        // A new install starts with Essentials; the User Guide shows every feature.
        FeaturePreset.everything.apply(to: &settings.prefs)
        // Rendering must never play a sound or tap the trackpad.
        settings.prefs.soundEffects = false
        settings.prefs.agentSound = false
        settings.prefs.hapticFeedback = false
        let services = AppServices(settings: settings)

        services.calendar.loadDemo()
        services.clipboard.loadDemo()
        services.shelf.loadDemo(paths: ["/System/Applications/Calculator.app", "/System/Applications/Notes.app",
                                        "/etc/hosts", "/System/Library/Desktop Pictures", "/usr/share/dict/words"])
        services.ports.loadDemo()
        services.ssh.loadDemo()
        services.system.loadDemo()
        services.battery.loadDemo()
        services.usage.loadDemo()
        // Permissions as on a fresh Mac where Calendars was allowed: shows both states.
        services.permissions.loadDemo([.accessibility: false, .calendar: true, .reminders: false,
                                       .camera: false, .screenRecording: false])

        let displayID: CGDirectDisplayID = 9_999
        var scenarios: [Scenario] = []
        let notched = NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                    notchRect: CGRect(x: 663.5, y: 950, width: 185, height: 32),
                                    hasHardwareNotch: true)
        let virtual = NotchGeometry.make(screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440), safeAreaTop: 0,
                                         auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 25)

        scenarios.append(Scenario("01-idle", notched, {
            services.dock.collapse()
        }))
        scenarios.append(Scenario("02-compact-media", notched, {
            // Loaded here (not up front) so 01-idle shows the island with no live activity.
            services.nowPlaying.loadDemo(artwork: SnapshotRenderer.demoArtwork())
            services.dock.collapse()
        }))
        scenarios.append(Scenario("03-compact-timer", notched, {
            services.timers.start(seconds: 25 * 60, label: "Focus")
        }))
        scenarios.append(Scenario("04-banner-command", notched, {
            services.timers.stop()
            services.activities.post(Banner(leading: .symbol("checkmark.circle.fill", .success), title: "npm run build",
                                            body: "Finished in 2m 14s · web-dashboard", style: .success, duration: 60,
                                            actionTitle: "Show", action: .custom("noop")))
        }))
        for (index, tab) in DockTab.defaultOrder.enumerated() where tab != .mirror {
            scenarios.append(Scenario(String(format: "%02d-expanded-%@", 10 + index, tab.rawValue), notched, {
                if index == 0 { services.activities.dismissBanner() }
                if tab == .timer { services.timers.start(seconds: 18 * 60 + 42, label: "Focus") }
                if tab == .agents {
                    services.hub.loadDemo(approval: false)
                    services.agents.loadDemo()
                }
                if tab == .notes { services.notes.text = "# Today\n- [ ] review PR #42\n- [x] deploy staging\n\nssh prod-api 'tail -f /var/log/app.log'" }
                services.dock.expand(tab: tab, screen: displayID)
            }))
        }
        scenarios.append(Scenario("30-virtual-notch-compact", virtual, {
            services.dock.collapse()
        }))
        scenarios.append(Scenario("31-virtual-notch-expanded", virtual, {
            services.dock.expand(tab: .home, screen: displayID)
        }))
        scenarios.append(Scenario("32-expanded-large-clipboard", notched, {
            services.settings.prefs.islandSize = .large
            services.dock.expand(tab: .clipboard, screen: displayID)
        }))
        // The agent hub: the compact pill, an approval, the Agents tab and a finished task.
        scenarios.append(Scenario("33-compact-agent-hub", notched, hovering: true, {
            services.settings.prefs.islandSize = .regular
            services.dock.collapse()
            services.activities.clearAll()
            services.settings.prefs.agentHubEnabled = true
            services.hub.loadDemo(approval: false)
        }))
        scenarios.append(Scenario("34-approval", notched, {
            services.hub.loadDemo(approval: true)
        }))
        scenarios.append(Scenario("35-expanded-agents-hub", notched, {
            services.hub.loadDemo(approval: false)
            services.dock.expand(tab: .agents, screen: displayID)
        }))
        scenarios.append(Scenario("36-banner-agent-finished", notched, {
            services.dock.collapse()
            services.hub.loadDemo(approval: false, finished: true)
        }))
        // Coding agents in a terminal, reported by the hooks turned on in Settings → AI → Agents → Terminal.
        scenarios.append(Scenario("37-expanded-agents-terminal", notched, {
            services.activities.clearAll()
            services.agents.loadDemo()
            AgentHubCard.initialPage = .terminal
            services.dock.expand(tab: .agents, screen: displayID)
        }))

        if showcase {
            scenarios += showcaseScenarios(services: services, notched: notched, displayID: displayID)
        }

        for scenario in scenarios {
            let name = scenario.name
            AgentHubCard.initialPage = nil
            scenario.setup()
            let model = NotchViewModel(displayID: displayID, geometry: scenario.geometry, dock: services.dock,
                                       activities: services.activities, settings: services.settings)
            model.isHovering = scenario.hovering
            model.isDropTargeted = scenario.dropTargeted
            // Showcase frames are 16:9 for the guide and the video; CI snapshots fit the island window.
            let window = CGSize(width: model.windowSize.width, height: model.windowSize.height)
            let size = showcase ? CGSize(width: window.width, height: max(window.height, (window.width * 9 / 16).rounded()))
                                : window
            let view = SnapshotBackdrop {
                IslandRootView(model: model)
                    .environmentObject(services.settings)
                    .environmentObject(services.dock)
                    .environmentObject(services.activities)
                    .environmentObject(services)
            }
            .frame(width: size.width, height: size.height)
            // The island's window is always dark (NotchWindowController), so render it that way.
            capture(view, size: size, to: directory.appendingPathComponent("\(name).png"), appearance: .darkAqua)
        }
        // Every Settings page, at the window's default size.
        let settingsSize = CGSize(width: 820, height: 600)
        services.uninstaller.loadDemo()
        // Pages keep the numbers the User Guide's pictures were named with; pages added later
        // take free numbers after them.
        let laterPages: [SettingsSection: Int] = [.gateway: 59, .aiTools: 68]
        let numberedPages = SettingsSection.allCases.filter { laterPages[$0] == nil }
        for section in SettingsSection.allCases {
            let navigation = SettingsNavigation()
            navigation.section = section
            let view = SettingsView(navigation: navigation)
                .environmentObject(services.settings)
                .environmentObject(services)
                .frame(width: settingsSize.width, height: settingsSize.height)
                .background(Color(nsColor: .windowBackgroundColor))
            let number = laterPages[section] ?? 40 + (numberedPages.firstIndex(of: section) ?? 0)
            let name = String(format: "%02d-settings-%@.png", number, section.rawValue)
            capture(view, size: settingsSize, to: directory.appendingPathComponent(name))
        }
        // Each feature's options, under Features.
        let featurePages = FeatureArea.allCases.filter(\.hasOptions)
        for (index, area) in featurePages.enumerated() {
            let navigation = SettingsNavigation()
            navigation.show(area)
            let view = SettingsView(navigation: navigation)
                .environmentObject(services.settings)
                .environmentObject(services)
                .frame(width: settingsSize.width, height: settingsSize.height)
                .background(Color(nsColor: .windowBackgroundColor))
            let name = String(format: "%02d-settings-feature-%@.png", 69 + index, area.rawValue)
            capture(view, size: settingsSize, to: directory.appendingPathComponent(name))
        }
        // Dark Mode for the two windows people see first.
        let darkGeneral = SettingsNavigation()
        darkGeneral.section = .general
        capture(SettingsView(navigation: darkGeneral)
                    .environmentObject(services.settings)
                    .environmentObject(services)
                    .frame(width: settingsSize.width, height: settingsSize.height)
                    .background(Color(nsColor: .windowBackgroundColor)),
                size: settingsSize, to: directory.appendingPathComponent("55-settings-general-dark.png"), appearance: .darkAqua)
        // The Agents window: a chat waiting on an approval, an automation, and the New Chat sheet.
        services.settings.prefs.agentHubEnabled = true
        services.hub.loadDemo(approval: true)
        let hubSize = CGSize(width: 1040, height: 700)
        var hubWindows: [(name: String, model: HubWindowModel, dark: Bool)] = []
        let chatModel = HubWindowModel()
        chatModel.selectedChatID = services.hub.chats.first?.id
        hubWindows.append(("91-hub-chat-dark", chatModel, true))
        let automationModel = HubWindowModel()
        automationModel.section = .automations
        automationModel.selectedAutomationID = services.hub.automations.first?.id
        hubWindows.append(("92-hub-automation", automationModel, false))
        // The chat again with its Notes & Files panel open, in a wider window.
        let notesModel = HubWindowModel()
        notesModel.selectedChatID = services.hub.chats.first?.id
        hubWindows.append(("94-hub-chat-notes", notesModel, false))
        // The start screen (nothing chosen), and a chat with a model through the gateway.
        hubWindows.append(("96-hub-start-dark", HubWindowModel(), true))
        let gatewayModel = HubWindowModel()
        gatewayModel.selectedChatID = AgentHub.demoGatewayChatID
        hubWindows.append(("97-hub-gateway-chat", gatewayModel, false))
        let hubDefaults = UserDefaults(suiteName: "app.skydock.snapshots.hub") ?? .standard
        for window in hubWindows {
            let showsNotes = window.name == "94-hub-chat-notes"
            hubDefaults.set(showsNotes, forKey: "SkyDock.agentHub.showContext")
            let size = showsNotes ? CGSize(width: 1240, height: 760) : hubSize
            let view = HubWindowView(model: window.model, hub: services.hub)
                .environmentObject(services.settings)
                .environmentObject(services)
                .defaultAppStorage(hubDefaults)
                .frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor))
            capture(view, size: size, to: directory.appendingPathComponent("\(window.name).png"),
                    appearance: window.dark ? .darkAqua : .aqua)
        }
        hubDefaults.removePersistentDomain(forName: "app.skydock.snapshots.hub")
        // A folder's project settings.
        let projectSheet = ProjectSettingsSheet(path: AgentHub.demoProject.path, hub: services.hub) {}
            .background(Color(nsColor: .windowBackgroundColor))
        capture(projectSheet, size: fittingSize(of: projectSheet, width: 520),
                to: directory.appendingPathComponent("82-hub-project.png"))
        // ⌘K: recent chats and commands.
        let search = HubSearchSheet(model: HubWindowModel(), hub: services.hub, services: services)
            .environmentObject(services.settings)
            .background(Color(nsColor: .windowBackgroundColor))
        capture(search, size: CGSize(width: 620, height: 460), to: directory.appendingPathComponent("81-hub-search.png"))
        // An answer's code block with its colours, and an edit as a diff, in Dark Mode.
        let codeAndDiff = VStack(alignment: .leading, spacing: 14) {
            CodeBlockView(code: AgentHub.demoCode, language: "swift")
            ToolRow(entry: ToolEntry(json: ["toolCallId": "d1", "title": "Edit checkout.test.ts", "kind": "edit",
                                            "status": "completed", "diffs": [AgentHub.demoDiff.json]]),
                    expandedAtStart: true)
        }
        .padding(20)
        .frame(width: 680)
        .background(Color(nsColor: .windowBackgroundColor))
        capture(codeAndDiff, size: fittingSize(of: codeAndDiff, width: 680),
                to: directory.appendingPathComponent("99-hub-code-diff-dark.png"), appearance: .darkAqua)
        // Settings → AI → Models → Usage, over a month of demo traffic.
        let usageDefaults = UserDefaults(suiteName: "app.skydock.snapshots.usage") ?? .standard
        usageDefaults.set(GatewayUsageWindow.week.rawValue, forKey: "gateway.usageWindow")
        let usage = Form { GatewayUsageGroup(hub: services.hub, providers: AgentHub.demoGatewayProviders) }
            .formStyle(.grouped)
            .environmentObject(services.settings)
            .defaultAppStorage(usageDefaults)
            .frame(width: 640, height: 720)
            .background(Color(nsColor: .windowBackgroundColor))
        capture(usage, size: CGSize(width: 640, height: 720), to: directory.appendingPathComponent("64-gateway-usage.png"))
        usageDefaults.removePersistentDomain(forName: "app.skydock.snapshots.usage")
        if let chat = services.hub.chats.first(where: { !$0.status.isActive && $0.origin == .user }) {
            let handoff = HandoffSheet(chat: chat, hub: services.hub) { _ in }
                .background(Color(nsColor: .windowBackgroundColor))
            capture(handoff, size: fittingSize(of: handoff, width: 640), to: directory.appendingPathComponent("95-hub-handoff.png"))
        }
        let newChat = NewChatSheet(draft: NewChatDraft(folder: "/Users/dev/web-dashboard", attachments: []), hub: services.hub) { _ in }
            .environmentObject(services.settings)
            .environmentObject(services)
            .background(Color(nsColor: .windowBackgroundColor))
        capture(newChat, size: fittingSize(of: newChat, width: 520), to: directory.appendingPathComponent("93-hub-new-chat.png"))
        services.hub.loadDemo(approval: false)
        // Uninstall: the confirmation, a run that needs attention, and Erase in Dark Mode.
        let sheets: [(name: String, phase: UninstallService.Phase, mode: UninstallService.Mode, dark: Bool)] = [
            ("56-uninstall-confirm", .idle, .uninstall, false),
            ("57-uninstall-review", .review, .uninstall, false),
            ("58-erase-confirm-dark", .idle, .erase, true),
        ]
        for sheet in sheets {
            let service = UninstallService()
            service.loadDemo(phase: sheet.phase, mode: sheet.mode)
            let view = UninstallSheet(service: service, mode: sheet.mode) {}
                .background(Color(nsColor: .windowBackgroundColor))
            let size = fittingSize(of: view, width: 460)
            capture(view, size: size, to: directory.appendingPathComponent("\(sheet.name).png"),
                    appearance: sheet.dark ? .darkAqua : .aqua)
        }
        // The welcome tour, every page, plus the first page in Dark Mode, with the features a
        // new install starts with.
        let tourSize = OnboardingView.size
        var tourCount = 0
        let shownFeatures = services.settings.prefs
        FeaturePreset.essentials.apply(to: &services.settings.prefs)
        for page in 0..<OnboardingView.pages {
            for dark in page == 0 ? [false, true] : [false] {
                let view = OnboardingView(permissions: services.permissions, initialPage: page) {}
                    .environmentObject(services.settings)
                    .environmentObject(services)
                    .background(Color(nsColor: .windowBackgroundColor))
                let name = String(format: "%02d-tour-%d%@.png", 60 + page, page + 1, dark ? "-dark" : "")
                capture(view, size: tourSize, to: directory.appendingPathComponent(name), appearance: dark ? .darkAqua : .aqua)
                tourCount += 1
            }
        }
        services.settings.prefs = shownFeatures
        // The Command Bar over a desktop: suggestions, a search, and a unit conversion in Dark Mode.
        let barDefaults = UserDefaults(suiteName: "app.skydock.snapshots.commandbar") ?? .standard
        barDefaults.removeObject(forKey: "SkyDock.commandBarRecents")
        let bars: [(name: String, query: String, dark: Bool)] = [
            ("65-command-bar", "", false), ("66-command-bar-search", "screen", false), ("67-command-bar-convert-dark", "10 km to mi", true),
        ]
        for bar in bars {
            let model = CommandBarModel(services: services, defaults: barDefaults)
            model.loadDemo(query: bar.query)
            let rows = model.results.count
            let size = CGSize(width: CommandBarView.width + 120, height: CommandBarView.height(rows: rows) + 100)
            let view = ZStack {
                LinearGradient(colors: [Color(red: 0.22, green: 0.42, blue: 0.75), Color(red: 0.55, green: 0.35, blue: 0.65)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                CommandBarView(model: model, blending: .withinWindow)
                    .frame(height: CommandBarView.height(rows: rows))
                    .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
            }
            capture(view, size: size, to: directory.appendingPathComponent("\(bar.name).png"), appearance: bar.dark ? .darkAqua : .aqua)
        }
        // Quick Ask: a question about code selected in Xcode, answered.
        let quickAsk = QuickAskModel(services: services)
        quickAsk.loadDemo(answered: true)
        let quickAskHeight = QuickAskView.height(for: quickAsk)
        let quickAskView = ZStack {
            LinearGradient(colors: [Color(red: 0.22, green: 0.42, blue: 0.75), Color(red: 0.55, green: 0.35, blue: 0.65)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            QuickAskView(model: quickAsk, blending: .withinWindow)
                .frame(height: quickAskHeight)
                .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
        }
        capture(quickAskView, size: CGSize(width: QuickAskView.width + 120, height: quickAskHeight + 100),
                to: directory.appendingPathComponent("98-quick-ask-dark.png"), appearance: .darkAqua)
        // For the demo video: the bar where it opens, under the notch, in the same 16:9 desktop
        // frame as the island renders.
        var desktopBars = 0
        if showcase {
            services.dock.collapse()
            let island = NotchViewModel(displayID: displayID, geometry: notched, dock: services.dock,
                                        activities: services.activities, settings: services.settings)
            let width = island.windowSize.width
            let size = CGSize(width: width, height: (width * 9 / 16).rounded())
            for (name, query) in [("68-command-bar-desktop", "text"), ("69-command-bar-desktop-convert", "10 km to mi")] {
                let model = CommandBarModel(services: services, defaults: barDefaults)
                model.loadDemo(query: query)
                let view = SnapshotBackdrop {
                    ZStack(alignment: .top) {
                        IslandRootView(model: island)
                            .environmentObject(services.settings)
                            .environmentObject(services.dock)
                            .environmentObject(services.activities)
                            .environmentObject(services)
                        CommandBarView(model: model, blending: .withinWindow)
                            .frame(width: CommandBarView.width, height: CommandBarView.height(rows: model.results.count))
                            .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
                            .padding(.top, (size.height * 0.2).rounded())
                    }
                }
                .frame(width: size.width, height: size.height)
                capture(view, size: size, to: directory.appendingPathComponent("\(name).png"))
                desktopBars += 1
            }
        }
        // Added up in steps: as one long sum inside the string, it takes older Swift compilers
        // too long to type-check, and the build fails.
        var rendered: Int = scenarios.count + sheets.count + tourCount
        rendered += SettingsSection.allCases.count + 1
        rendered += featurePages.count
        rendered += bars.count + desktopBars + hubWindows.count + 5
        print("Rendered \(rendered) snapshots to \(directory.path)")
    }

    /// Every live activity and banner, driven through the same services and command router the
    /// running app uses, so the pictures match what people see.
    private static func showcaseScenarios(services: AppServices, notched: NotchGeometry,
                                          displayID: CGDirectDisplayID) -> [Scenario] {
        let router = services.router
        func reset() {
            services.timers.stop()
            services.awake.stop(silently: true)
            services.dock.isFileDragActive = false
            services.settings.prefs.islandSize = Preferences().islandSize
            services.activities.clearAll()
            services.dock.collapse()
        }
        func send(_ command: String, _ params: [String: String]) {
            _ = router.handle(IPCRequest(command: command, params: params))
        }
        return [
            Scenario("70-peek-media", notched, hovering: true) {
                reset()
                services.nowPlaying.loadDemo(artwork: SnapshotRenderer.demoArtwork())
            },
            Scenario("71-hud-volume", notched) {
                reset()
                services.hud.showVolume(0.62, muted: false)
            },
            Scenario("72-hud-brightness", notched) {
                reset()
                services.hud.showBrightness(0.8)
            },
            Scenario("73-compact-charging", notched, hovering: true) {
                reset()
                services.battery.demoPowerEvent(pluggedIn: true, level: 0.64)
            },
            Scenario("74-banner-low-battery", notched) {
                reset()
                services.battery.demoPowerEvent(pluggedIn: false, level: 0.15)
            },
            Scenario("75-compact-meeting", notched, hovering: true) {
                reset()
                services.calendar.demoMeeting(startingIn: 4 * 60)
            },
            Scenario("76-banner-meeting", notched) {
                reset()
                services.calendar.demoMeeting(startingIn: 30)
            },
            Scenario("77-banner-notify", notched) {
                reset()
                send(IPCCommand.notify, ["title": "Backup finished", "body": "1,284 files · 2.3 GB", "style": "success"])
            },
            Scenario("78-banner-notify-error", notched) {
                reset()
                send(IPCCommand.notify, ["title": "Tests failed", "body": "3 of 214 failed · api", "style": "error"])
            },
            Scenario("79-compact-task", notched, hovering: true) {
                reset()
                send(IPCCommand.activityStart, ["id": "tests", "title": "npm test", "subtitle": "web-dashboard"])
                // Backdate the start so the elapsed clock reads like a real run, not 0:00.
                if var task = services.activities.activity(id: "task:tests") {
                    task.trailing = .elapsed(since: Date().addingTimeInterval(-102), .brandSky)
                    services.activities.set(task, lifetime: 600)
                }
            },
            Scenario("80-compact-progress", notched, hovering: true) {
                reset()
                send(IPCCommand.activityUpdate, ["id": "deploy", "title": "Deploying api", "subtitle": "Step 3 of 5",
                                                 "progress": "0.6"])
            },
            Scenario("82-banner-dev-server", notched) {
                reset()
                services.ports.demoAnnounceNewServer()
            },
            Scenario("83-banner-download", notched) {
                reset()
                services.downloads.demoDownloadFinished("Quarterly report.pdf")
            },
            Scenario("84-compact-awake", notched, hovering: true) {
                reset()
                services.awake.start(minutes: 90)
                services.activities.dismissBanner()
            },
            Scenario("85-compact-pomodoro", notched, hovering: true) {
                reset()
                services.timers.startPomodoro()
            },
            Scenario("86-expanded-shelf-drop", notched, dropTargeted: true) {
                reset()
                services.dock.expand(tab: .shelf, screen: displayID)
                services.dock.isFileDragActive = true
            },
            Scenario("87-idle-hover", notched, hovering: true) {
                reset()
            },
            Scenario("88-banner-memory", notched) {
                reset()
                services.activities.post(SystemAlerts.memoryBanner(critical: false))
            },
            Scenario("89-banner-disk", notched) {
                reset()
                services.activities.post(SystemAlerts.diskBanner(free: 6_800_000_000))
            },
            Scenario("90-banner-usage-limit", notched) {
                reset()
                let now = Date()
                let window = RateLimitWindow(usedPercent: 92, windowMinutes: 300, resetsAt: now.addingTimeInterval(47 * 60))
                services.activities.post(UsageService.limitBanner(window, now: now))
            },
        ]
    }

    /// The height a view wants at a fixed width.
    private static func fittingSize<V: View>(of view: V, width: CGFloat) -> CGSize {
        let hosting = NSHostingView(rootView: view.frame(width: width))
        return CGSize(width: width, height: ceil(hosting.fittingSize.height))
    }

    /// Renders `view` offscreen to a PNG in exactly one appearance. The window, the hosting
    /// view, SwiftUI's color scheme and the drawing pass all use `appearance`; otherwise system
    /// colors follow the Mac's own Light/Dark setting while SwiftUI doesn't, and text can come
    /// out invisible (white on white) when snapshots are made on a Mac in Dark Mode.
    private static func capture<V: View>(_ view: V, size: CGSize, to url: URL, appearance: NSAppearance.Name = .aqua) {
        let resolved = NSAppearance(named: appearance) ?? NSAppearance.currentDrawing()
        let isDark = resolved.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let hosting = NSHostingView(rootView: view.environment(\.colorScheme, isDark ? .dark : .light))
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.appearance = resolved
        let window = SnapshotWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: size.width, height: size.height),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = resolved
        window.contentView = hosting
        // A key window in an active app: otherwise switches, selected sidebar rows and default
        // buttons draw in their inactive (gray) style, which isn't what people see.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        // Let SwiftUI commit, Combine deliver and transitions finish.
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        resolved.performAsCurrentDrawingAppearance {
            hosting.layoutSubtreeIfNeeded()
            hosting.display()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: url)
            }
        }
        window.orderOut(nil)
        window.close()
    }

    /// Borderless windows can't normally become key; snapshots need one that can.
    private final class SnapshotWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    /// `swift run` has no app bundle, so AppKit's icon is a generic folder. When run from the
    /// repository, show the real icon so Settings and the tour look as they will when shipped.
    private static func useRepositoryIconIfUnbundled() {
        guard Bundle.main.bundleURL.pathExtension != "app" else { return }
        let path = FileManager.default.currentDirectoryPath + "/Resources/AppIcon-1024.png"
        if let icon = NSImage(contentsOfFile: path) { NSApp.applicationIconImage = icon }
    }

    private static func demoArtwork() -> NSImage {
        let size = NSSize(width: 300, height: 300)
        let image = NSImage(size: size)
        image.lockFocus()
        let gradient = NSGradient(colors: [NSColor(calibratedRed: 0.98, green: 0.36, blue: 0.55, alpha: 1),
                                           NSColor(calibratedRed: 0.35, green: 0.25, blue: 0.95, alpha: 1)])
        gradient?.draw(in: NSRect(origin: .zero, size: size), angle: -45)
        NSColor.white.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: NSRect(x: 105, y: 105, width: 90, height: 90)).fill()
        image.unlockFocus()
        return image
    }
}

/// Fake desktop + menu bar so the black island is visible in the PNG.
private struct SnapshotBackdrop<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.22, green: 0.42, blue: 0.75), Color(red: 0.55, green: 0.35, blue: 0.65)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Rectangle().fill(Color.white.opacity(0.18)).frame(height: 32)
            content()
        }
    }
}
