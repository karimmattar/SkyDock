import AppKit
import SkyDockKit

/// Warns in the island when the Mac needs attention: memory is running out, it is running hot,
/// or the startup disk is nearly full. Memory and heat are pushed by macOS (no polling); free
/// space is checked every 30 minutes and after waking. Each warning shows once until the
/// condition clears.
final class SystemAlerts {
    private let activities: ActivityCenter
    private let settings: SettingsStore
    private var memorySource: DispatchSourceMemoryPressure?
    private var thermalObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var diskTimer: Timer?
    private var warnedDisk = false
    private var warnedHeat = false

    /// Warn when free space drops below this, or below 5% of the disk if that is smaller.
    static let lowDiskBytes: Int64 = 10_000_000_000

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
    }

    private var enabled: Bool { settings.prefs.systemAlerts }

    func start() {
        guard memorySource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let event = source?.data else { return }
            if event.contains(.critical) || event.contains(.warning) { self.memoryPressure(critical: event.contains(.critical)) }
        }
        source.resume()
        memorySource = source

        thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in self?.thermalChanged() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                         object: nil, queue: .main) { [weak self] _ in self?.checkDisk() }
        let timer = Timer(timeInterval: 1800, repeats: true) { [weak self] _ in self?.checkDisk() }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        diskTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.checkDisk() }
    }

    func stop() {
        memorySource?.cancel()
        memorySource = nil
        diskTimer?.invalidate()
        diskTimer = nil
        [thermalObserver].compactMap { $0 }.forEach(NotificationCenter.default.removeObserver)
        [wakeObserver].compactMap { $0 }.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        thermalObserver = nil
        wakeObserver = nil
    }

    private func memoryPressure(critical: Bool) {
        guard enabled else { return }
        activities.post(Self.memoryBanner(critical: critical))
    }

    private func thermalChanged() {
        let state = ProcessInfo.processInfo.thermalState
        let hot = state == .serious || state == .critical
        defer { if !hot { warnedHeat = false } }
        guard enabled, hot, !warnedHeat else { return }
        warnedHeat = true
        activities.post(Self.heatBanner(critical: state == .critical))
    }

    private func checkDisk() {
        guard enabled else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // statfs is one system call. The "important usage" figure also counts space macOS can
            // purge, but has a system service work that out, so it's asked for only when space
            // already looks low (it is never smaller than what statfs reports).
            let home = NSHomeDirectory()
            var fs = statfs()
            guard statfs(home, &fs) == 0 else { return }
            let blockSize = Int64(fs.f_bsize)
            let total = Int64(fs.f_blocks) * blockSize
            guard total > 0 else { return }
            let threshold = min(Self.lowDiskBytes, Int64(Double(total) * 0.05))
            var free = Int64(fs.f_bavail) * blockSize
            if free < threshold * 2,
               let important = try? URL(fileURLWithPath: home)
                   .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
                free = max(free, important)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if free > threshold * 2 { self.warnedDisk = false }   // re-arm once space is freed
                guard free < threshold, !self.warnedDisk else { return }
                self.warnedDisk = true
                self.activities.post(Self.diskBanner(free: free))
            }
        }
    }

    // MARK: Banners (also rendered for the User Guide)

    static func memoryBanner(critical: Bool) -> Banner {
        Banner(key: "system-alert:memory", leading: .symbol("memorychip.fill", critical ? .failure : .warning),
               title: critical ? "Memory is almost full" : "Memory is running low",
               body: "Quitting apps you aren't using will speed things up.",
               style: critical ? .error : .warning, duration: 8, actionTitle: "Show", action: .openTab(.system))
    }

    static func heatBanner(critical: Bool) -> Banner {
        Banner(key: "system-alert:heat", leading: .symbol("thermometer.sun.fill", .failure),
               title: critical ? "Your Mac is very hot" : "Your Mac is running hot",
               body: "macOS is slowing it down to cool off. Heavy apps make it worse.",
               style: .warning, duration: 8, actionTitle: "Show", action: .openTab(.system))
    }

    static func diskBanner(free: Int64) -> Banner {
        Banner(key: "system-alert:disk", leading: .symbol("internaldrive.fill", .warning),
               title: "Your disk is almost full",
               body: "\(Format.bytes(Double(free))) left. Empty the Trash or remove large files.",
               style: .warning, duration: 8, actionTitle: "Storage",
               action: .openURL(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!))
    }
}
