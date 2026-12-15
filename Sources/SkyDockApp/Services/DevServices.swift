import AppKit
import Combine
import IOKit.pwr_mgt
import SwiftUI
import SkyDockKit

struct PortEntry: Identifiable, Equatable {
    var id: String { port.id }
    let port: ListeningPort
    let project: String?
}

/// Listening TCP ports of the user's processes (dev servers, databases…), with
/// "dev server started" activities. Reads sockets through libproc (`PortScanner`) off the main
/// thread, falling back to /usr/sbin/lsof.
final class PortsService: ObservableObject {
    /// Set by `loadDemo()` for snapshot rendering, where live updates would replace the demo
    /// data with this Mac's own (its processes, disk, battery, meetings).
    var isShowingDemo = false
    @Published private(set) var ports: [PortEntry] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isScanning = false

    private let activities: ActivityCenter
    private let settings: SettingsStore
    private var timer: Timer?
    private var foregroundSubscribers = 0
    private var known: Set<String>?
    private let queue = DispatchQueue(label: "app.skydock.ports", qos: .utility)

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
    }

    func start() {
        reschedule()
        refresh()
    }

    func subscribe() {
        foregroundSubscribers += 1
        if foregroundSubscribers == 1 { reschedule(); refresh() }
    }

    func unsubscribe() {
        foregroundSubscribers = max(0, foregroundSubscribers - 1)
        if foregroundSubscribers == 0 { reschedule() }
    }

    private func reschedule() {
        timer?.invalidate()
        timer = nil
        let interval: TimeInterval
        if foregroundSubscribers > 0 { interval = 3 }
        else if settings.prefs.notifyNewDevServers && settings.prefs.isActivityEnabled(.devServer) { interval = 12 }
        else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = interval * 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func settingsChanged() { reschedule() }

    func refresh() {
        guard !isScanning, !isShowingDemo else { return }
        isScanning = true
        queue.async { [weak self] in
            let parsed = PortScanner.listeningPorts()
                ?? LsofParser.parse(Shell.run("/usr/sbin/lsof", LsofParser.arguments, timeout: 8).stdout)
            var cwdCache: [Int32: String?] = [:]
            let entries = parsed.map { port -> PortEntry in
                if cwdCache[port.pid] == nil { cwdCache[port.pid] = ProcessList.cwd(of: port.pid) }
                let cwd = cwdCache[port.pid] ?? nil
                let project = cwd.flatMap { $0 == "/" || $0 == NSHomeDirectory() ? nil : ($0 as NSString).lastPathComponent }
                return PortEntry(port: port, project: project)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isScanning = false
                self.apply(entries)
            }
        }
    }

    var visiblePorts: [PortEntry] {
        settings.prefs.showSystemPorts ? ports : ports.filter { !$0.port.isSystemService }
    }

    private func apply(_ entries: [PortEntry]) {
        lastUpdated = Date()
        if entries != ports { ports = entries }
        let ids = Set(entries.filter { !$0.port.isSystemService }.map(\.id))
        defer { known = ids }
        guard let known, settings.prefs.notifyNewDevServers, settings.prefs.isActivityEnabled(.devServer) else { return }
        let fresh = entries.filter { ids.contains($0.id) && !known.contains($0.id) && $0.port.port >= 1024 }
        // Only announce the lowest new port per process (servers often bind several).
        var announcedPIDs = Set<Int32>()
        for entry in fresh.sorted(by: { $0.port.port < $1.port.port }) where announcedPIDs.insert(entry.port.pid).inserted {
            announce(entry)
        }
    }

    /// The "new dev server" banner, with an Open button for the local URL.
    private func announce(_ entry: PortEntry) {
        let name = entry.port.serviceHint ?? entry.port.command
        activities.post(Banner(key: "port:\(entry.port.port)", leading: .symbol("server.rack", .success),
                               title: "\(name) on :\(entry.port.port)",
                               body: entry.project.map { "\($0) · \(entry.port.command)" } ?? entry.port.command,
                               style: .success, duration: 5, actionTitle: "Open",
                               action: entry.port.localURL.map { .openURL($0) }))
    }

    func open(_ entry: PortEntry) {
        if let url = entry.port.localURL { NSWorkspace.shared.open(url) }
    }

    func copyURL(_ entry: PortEntry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("http://localhost:\(entry.port.port)", forType: .string)
    }

    /// Sends SIGTERM, then SIGKILL if the process is still alive after 2 seconds.
    func kill(_ entry: PortEntry) {
        let pid = entry.port.pid
        guard pid > 1, pid != getpid() else { return }
        _ = ProcessList.terminate(pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if Darwin.kill(pid, 0) == 0 { _ = ProcessList.terminate(pid, force: true) }
            self?.refresh()
        }
        activities.post(Banner(key: "port-kill", leading: .symbol("xmark.octagon.fill", .failure),
                               title: "Stopped \(entry.port.command)", body: "Port \(entry.port.port) · PID \(pid)",
                               style: .info, duration: 2.5))
    }
}

/// Hosts from ~/.ssh/config, opened in the default terminal via ssh:// URLs.
final class SSHService: ObservableObject {
    /// Set by `loadDemo()` for snapshot rendering, where live updates would replace the demo
    /// data with this Mac's own (its processes, disk, battery, meetings).
    var isShowingDemo = false
    @Published private(set) var hosts: [SSHHost] = []

    func reload() {
        guard !isShowingDemo else { return }
        let sshDir = NSHomeDirectory() + "/.ssh"
        guard let text = try? String(contentsOfFile: sshDir + "/config", encoding: .utf8) else {
            hosts = []
            return
        }
        hosts = SSHConfigParser.parse(text) { pattern in
            let expanded = (pattern as NSString).expandingTildeInPath
            let full = expanded.hasPrefix("/") ? expanded : sshDir + "/" + expanded
            return Self.glob(full).compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        }
    }

    static func glob(_ pattern: String) -> [String] {
        var result = glob_t()
        defer { globfree(&result) }
        guard Darwin.glob(pattern, 0, nil, &result) == 0 else { return [] }
        return (0..<Int(result.gl_pathc)).compactMap { result.gl_pathv[$0].map { String(cString: $0) } }
    }

    func connect(_ host: SSHHost) {
        var components = URLComponents()
        components.scheme = "ssh"
        components.host = host.alias
        if let url = components.url { NSWorkspace.shared.open(url) }
    }

    func copyCommand(_ host: SSHHost) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("ssh \(host.alias)", forType: .string)
    }
}

/// Prevents idle sleep (like `caffeinate`) via IOKit power assertions.
final class KeepAwakeService: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var until: Date?

    private let activities: ActivityCenter
    private let settings: SettingsStore
    private var assertion: IOPMAssertionID = 0
    private var expiryTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
        // A Timer's clock stops while the Mac sleeps: re-arm the end time from the wall clock.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.armExpiry()
        }
    }

    deinit {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    deinit {
        expiryTimer?.invalidate()
        if assertion != 0 { IOPMAssertionRelease(assertion) }
    }

    /// The longest timed Keep Awake: a week.
    static let maximumMinutes = 7 * 24 * 60

    func toggle() { isActive ? stop() : start() }

    private func armExpiry() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard isActive, let until else { return }
        let remaining = until.timeIntervalSinceNow
        guard remaining > 0 else { return stop() }
        let timer = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in self?.stop() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        expiryTimer = timer
    }

    func start(minutes: Int? = nil) {
        stop(silently: true)
        let type = (settings.prefs.awakeKeepsDisplayOn ? kIOPMAssertionTypePreventUserIdleDisplaySleep
                    : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
        let result = IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "SkyDock Keep Awake" as CFString, &assertion)
        guard result == kIOReturnSuccess else {
            Log.services.error("Keep awake assertion failed: \(result)")
            return
        }
        isActive = true
        if let minutes, minutes > 0 {
            until = Date().addingTimeInterval(TimeInterval(minutes * 60))
            armExpiry()
        } else {
            until = nil
        }
        // Keep Awake lives in the Dev tab, so it wears Dev's color and opens there.
        let tint = DockTab.dev.tint
        activities.set(LiveActivity(id: "awake", kind: .awake, leading: .symbol("cup.and.saucer.fill", tint),
                                    trailing: until.map { .countdown(end: $0, pausedRemaining: nil, tint) } ?? .none,
                                    title: "Keeping awake", tab: .dev))
        activities.post(Banner(key: "awake", leading: .symbol("cup.and.saucer.fill", tint), title: "Keep Awake on",
                               body: until.map { "Until \(DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short))" }
                                   ?? "Until you turn it off", duration: 2))
    }

    func stop(silently: Bool = false) {
        expiryTimer?.invalidate()
        expiryTimer = nil
        let wasActive = isActive
        if assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
        isActive = false
        until = nil
        activities.remove(id: "awake")
        if wasActive && !silently {
            activities.post(Banner(key: "awake", leading: .symbol("moon.fill", .white), title: "Keep Awake off", duration: 1.5))
        }
    }
}

// MARK: - Demo data (snapshot rendering only)

extension PortsService {
    /// Announces one of the demo servers as if it had just started.
    func demoAnnounceNewServer() {
        if let entry = ports.first(where: { $0.port.port == 5173 }) ?? ports.first { announce(entry) }
    }

    func loadDemo() {
        isShowingDemo = true
        ports = [
            PortEntry(port: ListeningPort(pid: 4312, command: "node", port: 3000, address: "127.0.0.1"), project: "web-dashboard"),
            PortEntry(port: ListeningPort(pid: 4388, command: "node", port: 5173, address: "*"), project: "skydock-site"),
            PortEntry(port: ListeningPort(pid: 902, command: "postgres", port: 5432, address: "127.0.0.1"), project: nil),
            PortEntry(port: ListeningPort(pid: 5120, command: "Python", port: 8000, address: "127.0.0.1"), project: "ml-api"),
        ]
        lastUpdated = Date()
    }
}

extension SSHService {
    func loadDemo() {
        isShowingDemo = true
        hosts = [SSHHost(alias: "prod-api", hostName: "10.0.4.12", user: "deploy"),
                 SSHHost(alias: "gpu-box", hostName: "gpu.internal", user: "karim", port: 2222),
                 SSHHost(alias: "github.com", hostName: "github.com", user: "git")]
    }
}
