import AppKit
import SwiftUI
import SkyDockKit

/// First-run tour in four short steps: where SkyDock lives, which parts to use, the
/// permissions those parts need, and a last check before opening the island. Choices apply
/// straight away, like everywhere else in Settings, so closing the window early keeps them.
struct OnboardingView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    @ObservedObject var permissions: PermissionsCenter
    @State private var page: Int
    @State private var showOtherPermissions = false
    @State private var showDeveloperSetup = false
    @State private var cliMessage: String?
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginMessage: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let finish: () -> Void

    static let pages = 4
    static let size = CGSize(width: 680, height: 580)

    init(permissions: PermissionsCenter, initialPage: Int = 0, finish: @escaping () -> Void) {
        self.permissions = permissions
        self._page = State(initialValue: initialPage)
        self.finish = finish
    }

    var body: some View {
        Group {
            switch page {
            case 0: welcomePage
            case 1: choosePage
            case 2: permissionsPage
            default: readyPage
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .transition(reduceMotion ? .opacity
                    : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                  removal: .move(edge: .leading).combined(with: .opacity)))
        .id(page)
        // The step dots and buttons float over the page in a glass bar on macOS 26.
        .bottomBar { footer }
        .frame(width: Self.size.width, height: Self.size.height)
        // Back from System Settings with a permission switched on: show it straight away.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: DS.Space.s) {
            HStack(spacing: 6) {
                ForEach(0..<Self.pages, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: index == page ? 16 : 7, height: 7)
                }
            }
            .animation(reduceMotion ? nil : DS.Motion.selection, value: page)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(page + 1) of \(Self.pages)")
            Spacer()
            if page > 0 {
                Button("Back") { go(to: page - 1) }
                    .glassButtonStyle()
                    .keyboardShortcut(.cancelAction)
            }
            Button(page == Self.pages - 1 ? "Open SkyDock" : "Continue") {
                if page == Self.pages - 1 { finish() } else { go(to: page + 1) }
            }
            .prominentGlassButtonStyle()
            .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
        .padding(.horizontal, DS.Space.xxl)
        .padding(.vertical, DS.Space.l)
    }

    private func go(to newPage: Int) {
        withAnimation(DS.Motion.content) { page = min(max(newPage, 0), Self.pages - 1) }
    }

    private func pageHeader(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var groupBackground: some View {
        RoundedRectangle.continuous(DS.Radius.group).fill(Color.groupFill)
    }

    // MARK: 1. Welcome

    private var hasNotch: Bool { NSScreen.screens.contains(where: \.hasHardwareNotch) }

    private var welcomePage: some View {
        VStack(spacing: 0) {
            hero
            VStack(spacing: DS.Space.s) {
                Text("Welcome to SkyDock").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Music, files, timers, your clipboard and AI agents, right at the top of your screen.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 56)
            VStack(alignment: .leading, spacing: DS.Space.m) {
                let prefs = settings.prefs
                findRow("laptopcomputer", Color(nsColor: .systemBlue),
                        hasNotch ? "Hover over the notch" : "Hover over the top of the screen",
                        prefs.toggleHotkeyEnabled
                            ? "Or press \(prefs.toggleHotkey.displayString) to open SkyDock from any app."
                            : "SkyDock opens right where you point.")
                if prefs.commandBarHotkeyEnabled {
                    findRow("magnifyingglass", Color(nsColor: .systemIndigo),
                            "Press \(prefs.commandBarHotkey.displayString) for the Command Bar",
                            "Find any tool, app or Mac command, and get quick answers.")
                }
                if prefs.showMenuBarIcon {
                    findRow("menubar.rectangle", Color(nsColor: .systemGray),
                            "Or use the menu bar icon",
                            "Settings, the Command Bar and this tour are always there.")
                }
            }
            .frame(maxWidth: 470, alignment: .leading)
            .padding(.top, DS.Space.xxl)
        }
    }

    /// The brand's sky (a night sky in Dark Mode) with the icon resting on the clouds.
    private var hero: some View {
        ZStack(alignment: .bottom) {
            BrandSky(ground: Color(nsColor: .windowBackgroundColor), cloudHeight: 70)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 92, height: 92)
                .shadow(color: .black.opacity(0.22), radius: 10, y: 6)
                .padding(.bottom, 26)
                .accessibilityHidden(true)
        }
        .frame(height: 176)
        .ignoresSafeArea(.container, edges: .top)
    }

    private func findRow(_ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            SettingsTile(symbol: symbol, color: color, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 2. Make it yours

    private var choosePage: some View {
        let selected = FeaturePreset.matching(settings.prefs)
        return ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                pageHeader("Make SkyDock yours",
                           "Start from a set, then switch any part on or off. What you switch off doesn't run at all.")
                // Equal-height cards, whatever their descriptions wrap to.
                HStack(alignment: .top, spacing: DS.Space.m) {
                    ForEach(FeaturePreset.allCases) { preset in
                        presetCard(preset, isSelected: preset == selected)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: DS.Space.xl), GridItem(.flexible())],
                          alignment: .leading, spacing: DS.Space.m) {
                    ForEach(FeatureArea.allCases) { area in areaToggle(area) }
                }
                .padding(DS.Space.m + 2)
                .background(groupBackground)
            }
            .padding(.horizontal, 36)
            .padding(.top, 32)
            .padding(.bottom, DS.Space.l)
        }
    }

    private func presetCard(_ preset: FeaturePreset, isSelected: Bool) -> some View {
        Button {
            withAnimation(DS.Motion.selection) { preset.apply(to: &settings.prefs) }
        } label: {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                HStack {
                    Image(systemName: preset.symbolName)
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
                }
                Text(preset.title).font(.headline)
                Text(preset.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DS.Space.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle.continuous(DS.Radius.group)
                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.groupFill))
            .overlay(RoundedRectangle.continuous(DS.Radius.group)
                .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 2 : 1))
            .contentShape(RoundedRectangle.continuous(DS.Radius.group))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preset.title)
        .accessibilityValue(preset.subtitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func areaToggle(_ area: FeatureArea) -> some View {
        let canTurnOff = area.canTurnOff(in: settings.prefs)
        return Toggle(isOn: Binding(get: { area.isOn(in: settings.prefs) },
                                    set: { on in area.set(on, in: &settings.prefs) })) {
            HStack(spacing: DS.Space.s + 2) {
                SettingsTile(symbol: area.symbolName, color: area.tint, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(area.title).fontWeight(.medium)
                    Text(area.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: DS.Space.xs)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(!canTurnOff)
        .help(canTurnOff ? area.subtitle : "The island always keeps at least one tab.")
    }

    // MARK: 3. Permissions

    private var permissionsPage: some View {
        let prefs = settings.prefs
        let needed = PermissionKind.allCases.filter { $0.isNeededNow(prefs) }
        let others = PermissionKind.allCases.filter { !$0.isNeededNow(prefs) }
        return ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                pageHeader("Permissions",
                           "Only what your choices need. Anything else is asked the first time you use it, and every permission is optional.")
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text("For your choices").font(.headline).accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: DS.Space.m) {
                        if needed.isEmpty {
                            Label("Nothing you chose needs a permission.", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(Array(needed.enumerated()), id: \.element) { index, kind in
                            if index > 0 { Divider() }
                            permissionRow(kind, prefs: prefs)
                        }
                    }
                    .padding(DS.Space.m + 2)
                    .background(groupBackground)
                }
                DisclosureGroup(isExpanded: $showOtherPermissions) {
                    VStack(alignment: .leading, spacing: DS.Space.m) {
                        ForEach(Array(others.enumerated()), id: \.element) { index, kind in
                            if index > 0 { Divider() }
                            permissionRow(kind, prefs: prefs)
                        }
                    }
                    .padding(DS.Space.m + 2)
                    .background(groupBackground)
                    .padding(.top, DS.Space.s)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Other permissions").font(.headline)
                        Text("For features you turn on later. You can also allow them in Settings → Permissions.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 32)
            .padding(.bottom, DS.Space.l)
        }
        .onAppear { permissions.refresh() }
    }

    private func permissionRow(_ kind: PermissionKind, prefs: Preferences) -> some View {
        PermissionRow(kind: kind,
                      usedBy: kind == .automation ? [] : kind.uses(prefs).filter(\.active).map(\.feature),
                      warning: permissions.deniedNote(kind)) {
            PermissionAccessControl(kind: kind, permissions: permissions)
        }
    }

    // MARK: 4. Ready

    private var readyPage: some View {
        let prefs = settings.prefs
        return ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                pageHeader("You're all set",
                           hasNotch ? "SkyDock is in your notch. Here's how to reach it, and one last choice."
                                    : "SkyDock is at the top of your screen. Here's how to reach it, and one last choice.")
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    Toggle(isOn: Binding(get: { launchAtLogin }, set: { value in
                        loginMessage = LaunchAtLogin.set(value)
                        launchAtLogin = LaunchAtLogin.isEnabled
                    })) {
                        VStack(alignment: .leading, spacing: 1) {
                            // Same name as the switch in Settings → General.
                            Text("Launch SkyDock at login")
                            Text("So the island is there every time you start your Mac.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    if let loginMessage {
                        Label {
                            Text(loginMessage).foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
                        }
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(DS.Space.m + 2)
                .background(groupBackground)

                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text("Shortcuts").font(.headline).accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: DS.Space.s + 2) {
                        if prefs.toggleHotkeyEnabled {
                            shortcutRow("Open or close the island", prefs.toggleHotkey)
                        }
                        if prefs.commandBarHotkeyEnabled {
                            shortcutRow("Command Bar", prefs.commandBarHotkey)
                        }
                        if prefs.clipboardHotkeyEnabled, FeatureArea.clipboard.isOn(in: prefs) {
                            shortcutRow("Clipboard history", prefs.clipboardHotkey)
                        }
                        Text("Change them in Settings → Shortcuts.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(DS.Space.m + 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(groupBackground)
                }

                DisclosureGroup(isExpanded: $showDeveloperSetup) {
                    developerSetup.padding(.top, DS.Space.s)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("For developers").font(.headline)
                        Text("The skydock command for your terminal, scripts and AI coding agents.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 32)
            .padding(.bottom, DS.Space.l)
        }
    }

    private func shortcutRow(_ title: String, _ combo: KeyCombo) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(combo.displayString)
                .font(.body.monospaced())
                .padding(.horizontal, DS.Space.s)
                .padding(.vertical, DS.Space.xxs)
                .background(RoundedRectangle.continuous(DS.Radius.small).fill(Color.primary.opacity(0.07)))
        }
        .accessibilityElement(children: .combine)
    }

    private var developerSetup: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .top, spacing: DS.Space.m) {
                SettingsTile(symbol: "terminal.fill", color: FeatureArea.dev.tint, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Command-line tool")
                    Text(CLIInstaller.installedPath.map { "Installed at \($0)." }
                         ?? (cliMessage ?? "Adds skydock to /usr/local/bin, or ~/.local/bin."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DS.Space.s)
                if CLIInstaller.installedPath == nil {
                    Button("Install") { cliMessage = CLIInstaller.install().message }
                }
            }
            Divider()
            HStack(alignment: .top, spacing: DS.Space.m) {
                SettingsTile(symbol: "sparkles", color: FeatureArea.agents.tint, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI coding agents")
                    Text("Turn on Settings → AI → Agents to chat with Claude, GPT, Gemini and Antigravity, approve their actions from the notch, and run automations. To follow agents you run in a terminal, turn on Terminal Sessions in Settings → AI → Terminal.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text("Try it in Terminal").font(.caption).foregroundStyle(.secondary)
                Text("skydock notify \"Hello from the terminal\" --style success")
                Text("skydock timer 25m Focus")
            }
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
        }
        .padding(DS.Space.m + 2)
        .background(groupBackground)
    }
}

/// The brand's clouds: two banks of circles on a flat base, the back one fainter. Bumps come
/// from the same deterministic formula as the brand art (`cloud_bumps` in scripts/brand/render.py).
struct CloudBank: View {
    let color: Color
    var backColor: Color? = nil
    var backOpacity: Double = 0.5

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                bank(width: w, height: h, base: h * 0.58, step: h * 0.6, radius: (h * 0.26)...(h * 0.5), phase: 1.3,
                     color: backColor ?? color)
                    .opacity(backOpacity)
                bank(width: w, height: h, base: h * 0.8, step: h * 0.52, radius: (h * 0.2)...(h * 0.42), phase: 0.4,
                     color: color)
            }
        }
        .accessibilityHidden(true)
    }

    static func bumps(width: CGFloat, step: CGFloat, radius: ClosedRange<CGFloat>, phase: Double) -> [(x: CGFloat, r: CGFloat)] {
        var bumps: [(x: CGFloat, r: CGFloat)] = []
        var x = -step / 2
        var i = 0.0
        while x < width + step, step > 0 {
            let wave = 0.5 + 0.5 * sin(i * 2.39996 + phase) * cos(i * 0.9 + phase / 2)
            bumps.append((x, radius.lowerBound + (radius.upperBound - radius.lowerBound) * CGFloat(wave)))
            x += step * CGFloat(0.75 + 0.5 * (0.5 + 0.5 * sin(i * 1.7 + phase)))
            i += 1
        }
        return bumps
    }

    private func bank(width: CGFloat, height: CGFloat, base: CGFloat, step: CGFloat, radius: ClosedRange<CGFloat>,
                      phase: Double, color: Color) -> some View {
        let puffs = Self.bumps(width: width, step: step, radius: radius, phase: phase)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(color)
                .frame(width: width, height: max(0, height - base))
                .offset(y: base)
            ForEach(puffs.indices, id: \.self) { index in
                let r = puffs[index].r
                Circle().fill(color)
                    .frame(width: r * 2, height: r * 2)
                    .offset(x: puffs[index].x - r, y: base - r)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .compositingGroup()
    }
}

/// A few fixed stars for the night sky in Dark Mode.
struct StarField: View {
    var count = 22

    var body: some View {
        GeometryReader { geo in
            ForEach(0..<count, id: \.self) { i in
                // A fixed hash per star: scattered like a real sky, identical on every launch.
                let x = Self.hash(Double(i + 1) * 12.9898)
                let y = Self.hash(Double(i + 1) * 78.233)
                let size = 1.0 + (Double(i % 3) * 0.6)
                Circle()
                    .fill(Color.white.opacity(0.35 + Double(i % 4) * 0.15))
                    .frame(width: size, height: size)
                    .offset(x: geo.size.width * x, y: geo.size.height * y * 0.7)
            }
        }
        .accessibilityHidden(true)
    }

    private static func hash(_ value: Double) -> Double {
        let h = sin(value) * 43758.5453
        return h - h.rounded(.down)
    }
}

/// The brand sky: day gradient, or night gradient with stars in Dark Mode, with clouds that
/// melt into `ground` (the surface below). Used by the welcome tour and About.
struct BrandSky: View {
    let ground: Color
    let cloudHeight: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let night = colorScheme == .dark
        ZStack(alignment: .bottom) {
            LinearGradient(colors: night ? [.brandNightTop, .brandNightBottom] : [.brandDaybreak, .brandSky],
                           startPoint: .top, endPoint: .bottom)
            if night { StarField() }
            CloudBank(color: ground, backColor: night ? .white : nil, backOpacity: night ? 0.1 : 0.5)
                .frame(height: cloudHeight)
        }
        // The back clouds' lowest puffs reach past the bottom edge; at night they'd show as
        // faint shapes on the window below.
        .clipped()
    }
}

/// Hosts the welcome tour. Closing the window counts as finishing it, so the tour doesn't
/// come back at every launch for someone who just wanted it gone.
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    /// Called once: `true` when the tour's own Done button closed it, `false` for the close button.
    private var onClose: ((_ completedTour: Bool) -> Void)?

    init(services: AppServices, onClose: @escaping (_ completedTour: Bool) -> Void) {
        self.onClose = onClose
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: OnboardingView.size),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let root = OnboardingView(permissions: services.permissions) { [weak self] in
            self?.report(completedTour: true)
            self?.close()
        }
        .environmentObject(services.settings)
        .environmentObject(services)
        window.contentViewController = NSHostingController(rootView: root)
    }

    func windowWillClose(_ notification: Notification) {
        report(completedTour: false)
    }

    private func report(completedTour: Bool) {
        let callback = onClose
        onClose = nil
        callback?(completedTour)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show() {
        guard let window else { return }
        if !window.isVisible { window.place(contentSize: OnboardingView.size) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
