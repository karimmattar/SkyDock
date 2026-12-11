import AppKit
import SwiftUI
import SkyDockKit

/// First-run tour: what SkyDock does, optional permissions and developer setup.
///
/// Laid out like Apple's own setup screens: a large title with one line of explanation, content
/// grouped on cards, a page indicator, and the primary button bottom right (Return).
struct OnboardingView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    @ObservedObject var permissions: PermissionsCenter
    @State private var page: Int
    @State private var cliMessage: String?
    @State private var cliCopied = false
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let finish: () -> Void

    static let pages = 3
    /// The tour window's content size.
    static let size = CGSize(width: 680, height: 580)
    /// Margin around the page content, as in Apple's setup assistants.
    private static let margin: CGFloat = 40

    init(permissions: PermissionsCenter, initialPage: Int = 0, finish: @escaping () -> Void) {
        self.permissions = permissions
        self._page = State(initialValue: initialPage)
        self.finish = finish
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case 0: welcome
                case 1: permissionsPage.padding(.horizontal, Self.margin).padding(.top, 36)
                default: developerPage.padding(.horizontal, Self.margin).padding(.top, 36)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(reduceMotion ? .opacity
                        : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                      removal: .move(edge: .leading).combined(with: .opacity)))
            .id(page)

            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .tint(settings.accent)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: DS.Space.m) {
            PageIndicator(count: Self.pages, current: page, tint: settings.accent)
            Spacer()
            if page > 0 {
                Button("Back") { withAnimation(DS.Motion.content) { page -= 1 } }
                    .controlSize(.large)
                    .capsuleButtonShape()
            }
            Button(page == Self.pages - 1 ? "Start Using SkyDock" : "Continue") {
                if page == Self.pages - 1 {
                    finish()
                } else {
                    withAnimation(DS.Motion.content) { page += 1 }
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .capsuleButtonShape()
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, DS.Space.xxl)
        .padding(.vertical, DS.Space.l)
    }

    // MARK: Welcome

    private var welcomeLine: String {
        let hotkey = settings.prefs.toggleHotkey.displayString
        if NSScreen.screens.contains(where: \.hasHardwareNotch) {
            return "Your notch is now a live island. Hover over it, or press \(hotkey), to open it."
        }
        return "SkyDock lives at the top center of your screen. Hover there, or press \(hotkey), to open it."
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            hero
            VStack(spacing: DS.Space.s) {
                Text("Welcome to SkyDock").font(.largeTitle.bold())
                Text(welcomeLine)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 500)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: DS.Space.m), GridItem(.flexible())],
                          alignment: .leading, spacing: DS.Space.m) {
                    feature("music.note", .systemPink, "Now Playing", "Controls and a live activity for any player")
                    feature("tray.full.fill", .systemBlue, "File Shelf", "Drop files on the notch, AirDrop them")
                    feature("doc.on.clipboard.fill", .systemTeal, "Clipboard", "History with JSON, JWT and Base64 tools")
                    feature("sparkles", .systemPurple, "AI Agents", "Claude Code, Codex and Gemini status")
                    feature("terminal.fill", .darkGray, "Dev Hub", "Ports, dev servers, SSH, keep awake")
                    feature("timer", .systemOrange, "Focus", "Timers, Pomodoro, calendar and meetings")
                }
                .padding(.top, DS.Space.l)
            }
            .padding(.horizontal, Self.margin)
            .padding(.top, DS.Space.xs)
        }
    }

    /// The brand's sky (a night sky in Dark Mode) with the icon resting on the clouds.
    private var hero: some View {
        ZStack(alignment: .bottom) {
            BrandSky(ground: Color(nsColor: .windowBackgroundColor), cloudHeight: 70)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
                .padding(.bottom, 22)
                .accessibilityHidden(true)
        }
        .frame(height: 170)
        .ignoresSafeArea(.container, edges: .top)
    }

    private func feature(_ symbol: String, _ color: NSColor, _ title: String, _ text: String) -> some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            SettingsTile(symbol: symbol, color: Color(nsColor: color), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        // Room for two lines of description, so every card in the grid is the same height.
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.m - 2)
        .tourPanel()
        .accessibilityElement(children: .combine)
    }

    // MARK: Permissions

    private var permissionsPage: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            pageHeader(symbol: "lock.shield.fill", color: .systemBlue, title: "Optional permissions",
                       subtitle: "SkyDock works without any of them. Each one turns on a little more.")
            VStack(spacing: 0) {
                let kinds = [PermissionKind.calendar, .reminders, .accessibility]
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    if index > 0 { Divider().padding(.leading, 56) }
                    permissionRow(kind)
                }
            }
            .tourPanel()
            Label("You can change these at any time in Settings → Permissions.", systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .onAppear { permissions.refresh() }
    }

    private func permissionRow(_ kind: PermissionKind) -> some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            SettingsTile(symbol: kind.symbol, color: Color(nsColor: Self.color(for: kind)), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).font(.headline)
                Text(kind.purpose).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.s)
            if permissions.granted[kind] == true {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.success)
            } else {
                Button("Allow…") {
                    switch kind {
                    case .calendar: services.calendar.requestCalendarAccess()
                    case .reminders: services.calendar.requestRemindersAccess()
                    default: permissions.requestAccessibility()
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { permissions.refresh() }
                }
                .capsuleButtonShape()
            }
        }
        .padding(DS.Space.m)
    }

    private static func color(for kind: PermissionKind) -> NSColor {
        switch kind {
        case .calendar: return .systemRed
        case .reminders: return .systemOrange
        case .accessibility: return .systemBlue
        case .camera: return .systemGreen
        case .automation: return .systemGray
        }
    }

    // MARK: Developers

    private static let examples = [
        "skydock notify \"Hello from the terminal\" --style success",
        "skydock run -- sleep 5",
        "skydock timer 25m Focus",
    ]

    private var developerPage: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            pageHeader(symbol: "terminal.fill", color: .darkGray, title: "For developers",
                       subtitle: "Let terminals, scripts and AI coding agents light up the island.")
            VStack(spacing: 0) {
                HStack(spacing: DS.Space.m) {
                    SettingsTile(symbol: "terminal.fill", color: Color(white: 0.28), size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Command-line tool").font(.headline)
                        Text(CLIInstaller.installedPath.map { "Installed at \($0)" }
                             ?? (cliMessage ?? "Adds skydock to /usr/local/bin (or ~/.local/bin)."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: DS.Space.s)
                    if CLIInstaller.installedPath == nil {
                        Button("Install") { cliMessage = CLIInstaller.install().message }
                            .capsuleButtonShape()
                    } else {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.success).font(.title3)
                            .accessibilityLabel("Installed")
                    }
                }
                .padding(DS.Space.m)
                Divider().padding(.leading, 56)
                HStack(spacing: DS.Space.m) {
                    SettingsTile(symbol: "sparkles", color: Color(nsColor: .systemPink), size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI coding agents").font(.headline)
                        Text("Turn on hooks for Claude Code, Codex and Gemini CLI in the Agents tab or Settings → AI Agents.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(DS.Space.m)
                Divider().padding(.leading, 56)
                HStack(spacing: DS.Space.m) {
                    SettingsTile(symbol: "power", color: Color(nsColor: .systemGreen), size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Launch SkyDock at login").font(.headline)
                        Text("Keep the island ready whenever you start your Mac.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: DS.Space.s)
                    // Offered at the end of the tour, where people decide to keep the app.
                    Toggle("Launch SkyDock at login", isOn: Binding(get: { launchAtLogin }, set: { value in
                        LaunchAtLogin.set(value)
                        launchAtLogin = LaunchAtLogin.isEnabled
                    }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
                .padding(DS.Space.m)
            }
            .tourPanel()

            VStack(alignment: .leading, spacing: DS.Space.xs + 1) {
                HStack {
                    Text("Try it").font(.headline)
                    Spacer()
                    Button(cliCopied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.examples.joined(separator: "\n"), forType: .string)
                        cliCopied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { cliCopied = false }
                    }
                    .controlSize(.small)
                    .capsuleButtonShape()
                }
                ForEach(Self.examples, id: \.self) { line in
                    Text(verbatim: "$ " + line)
                }
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
            .padding(DS.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tourPanel()
            Spacer(minLength: 0)
        }
    }

    // MARK: Pieces

    private func pageHeader(symbol: String, color: NSColor, title: String, subtitle: String) -> some View {
        HStack(alignment: .center, spacing: DS.Space.l) {
            SettingsTile(symbol: symbol, color: Color(nsColor: color), size: 48)
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(title).font(.largeTitle.bold())
                Text(subtitle).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Page dots like Apple's: the current page is a longer capsule in the accent color.
struct PageIndicator: View {
    let count: Int
    let current: Int
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: DS.Space.s - 2) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? tint : Color.secondary.opacity(0.3))
                    .frame(width: index == current ? 22 : 7, height: 7)
            }
        }
        .animation(reduceMotion ? nil : DS.Motion.selection, value: current)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

extension View {
    /// A grouped panel in the tour: the content background with a hairline, as in System Settings.
    func tourPanel() -> some View {
        background(RoundedRectangle.continuous(DS.Radius.panel).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle.continuous(DS.Radius.panel).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }

    /// Capsule-shaped buttons (macOS 14 and later; the default shape before).
    @ViewBuilder
    func capsuleButtonShape() -> some View {
        if #available(macOS 14.0, *) {
            self.buttonBorderShape(.capsule)
        } else {
            self
        }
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
