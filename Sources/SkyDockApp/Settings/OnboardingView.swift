import AppKit
import SwiftUI
import SkyDockKit

/// First-run tour: what SkyDock does, optional permissions and developer setup.
struct OnboardingView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices
    @ObservedObject var permissions: PermissionsCenter
    @State private var page: Int
    @State private var cliMessage: String?
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let finish: () -> Void

    static let pages = 3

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
                case 1: permissionsPage.padding(.horizontal, 36).padding(.top, 30)
                default: developerPage.padding(.horizontal, 36).padding(.top, 30)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(reduceMotion ? .opacity
                        : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                      removal: .move(edge: .leading).combined(with: .opacity)))
            .id(page)

            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<Self.pages, id: \.self) { index in
                        Circle().fill(index == page ? settings.accent : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Page \(page + 1) of \(Self.pages)")
                if page == Self.pages - 1 {
                    // Offered at the end of the tour, where people decide to keep the app.
                    Toggle("Launch SkyDock at login", isOn: Binding(get: { launchAtLogin }, set: { value in
                        LaunchAtLogin.set(value)
                        launchAtLogin = LaunchAtLogin.isEnabled
                    }))
                    .toggleStyle(.checkbox)
                    .padding(.leading, DS.Space.m)
                }
                Spacer()
                if page > 0 {
                    Button("Back") { withAnimation(DS.Motion.content) { page -= 1 } }
                }
                Button(page == Self.pages - 1 ? "Start Using SkyDock" : "Continue") {
                    if page == Self.pages - 1 {
                        finish()
                    } else {
                        withAnimation(DS.Motion.content) { page += 1 }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 640, height: 520)
        .tint(settings.accent)
    }

    private var welcomeLine: String {
        let hotkey = settings.prefs.toggleHotkey.displayString
        if NSScreen.screens.contains(where: \.hasHardwareNotch) {
            return "Your notch is now a live island. Hover over it (or press \(hotkey)) to open it."
        }
        return "SkyDock lives at the top center of your screen. Hover there (or press \(hotkey)) to open it."
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            hero
            VStack(spacing: DS.Space.m) {
                Text("Welcome to SkyDock").font(.largeTitle.bold())
                Text(welcomeLine)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: DS.Space.xl), GridItem(.flexible())],
                          alignment: .leading, spacing: DS.Space.m) {
                    feature("music.note", .systemPink, "Now Playing", "Controls & live activity for any player")
                    feature("tray.full.fill", .systemBlue, "File Shelf", "Drop files on the notch, AirDrop them")
                    feature("doc.on.clipboard.fill", .systemTeal, "Clipboard", "History with JSON/JWT/Base64 tools")
                    feature("sparkles", .systemPurple, "AI Agents", "Claude Code, Codex & Gemini status")
                    feature("terminal.fill", .darkGray, "Dev Hub", "Ports, dev servers, SSH, keep-awake")
                    feature("timer", .systemOrange, "Focus", "Timers, Pomodoro, calendar & meetings")
                }
                .padding(.top, DS.Space.s)
            }
            .padding(.horizontal, 36)
            .padding(.top, DS.Space.xs)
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

    private func feature(_ symbol: String, _ color: NSColor, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m - 2) {
            SettingsTile(symbol: symbol, color: Color(nsColor: color), size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var permissionsPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Optional permissions").font(.title.bold())
            Text("Everything is optional and can be changed later in Settings → Permissions.")
                .foregroundStyle(.secondary)
            ForEach([PermissionKind.calendar, .reminders, .accessibility]) { kind in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: kind.symbol).font(.title2).frame(width: 30).foregroundStyle(settings.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.title).font(.headline)
                        Text(kind.purpose).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if permissions.granted[kind] == true {
                        Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow…") {
                            switch kind {
                            case .calendar: services.calendar.requestCalendarAccess()
                            case .reminders: services.calendar.requestRemindersAccess()
                            default: permissions.requestAccessibility()
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { permissions.refresh() }
                        }
                    }
                }
                .padding(DS.Space.m)
                .background(RoundedRectangle.continuous(DS.Radius.group).fill(Color(nsColor: .controlBackgroundColor)))
            }
            Spacer()
        }
        .onAppear { permissions.refresh() }
    }

    private var developerPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("For developers").font(.title.bold())
            Text("Install the skydock command so terminals, scripts and AI coding agents can light up the island.")
                .foregroundStyle(.secondary)
            HStack {
                Image(systemName: "terminal").font(.title2).frame(width: 30).foregroundStyle(settings.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Command-line tool").font(.headline)
                    Text(CLIInstaller.installedPath.map { "Installed at \($0)" } ?? (cliMessage ?? "Adds skydock to /usr/local/bin (or ~/.local/bin)."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if CLIInstaller.installedPath == nil {
                    Button("Install") {
                        cliMessage = CLIInstaller.install().message
                    }
                }
            }
            .padding(DS.Space.m)
            .background(RoundedRectangle.continuous(DS.Radius.group).fill(Color(nsColor: .controlBackgroundColor)))

            HStack {
                Image(systemName: "sparkles").font(.title2).frame(width: 30).foregroundStyle(settings.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI coding agents").font(.headline)
                    Text("Turn on hooks for Claude Code, Codex and Gemini CLI in the Agents tab or Settings → AI Agents.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(DS.Space.m)
            .background(RoundedRectangle.continuous(DS.Radius.group).fill(Color(nsColor: .controlBackgroundColor)))

            VStack(alignment: .leading, spacing: 4) {
                Text("Try it:").font(.headline)
                Text("skydock notify \"Hello from the terminal\" --style success")
                Text("skydock run -- sleep 5")
                Text("skydock timer 25m Focus")
            }
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            Spacer()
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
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
        if !window.isVisible { window.place(contentSize: NSSize(width: 640, height: 520)) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
