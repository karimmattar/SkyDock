import AppKit
import Combine
import Darwin
import IOKit
import IOKit.ps
import SwiftUI
import SkyDockKit

struct ProcessUsage: Identifiable, Equatable {
    var id: Int32 { pid }
    let pid: Int32
    let name: String
    let cpu: Double
    let memory: UInt64
}

/// CPU, memory, GPU, network, disk and top processes. Samples only while someone is
/// looking (`subscribe()`), so the monitor costs nothing when the System tab is closed.
final class SystemMonitor: ObservableObject {
    /// Set by `loadDemo()` for snapshot rendering, where live updates would replace the demo
    /// data with this Mac's own (its processes, disk, battery, meetings).
    var isShowingDemo = false
    @Published private(set) var cpu: Double = 0
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var memoryUsed: Double = 0
    @Published private(set) var memoryTotal: Double = Double(ProcessInfo.processInfo.physicalMemory)
    @Published private(set) var memoryPressure: Int = 1
    @Published private(set) var gpu: Double?
    @Published private(set) var netIn: Double = 0
    @Published private(set) var netOut: Double = 0
    @Published private(set) var netHistory: [Double] = []
    @Published private(set) var diskFree: Double = 0
    @Published private(set) var diskTotal: Double = 0
    @Published private(set) var topProcesses: [ProcessUsage] = []
    /// How many processes the System tab lists: enough to fill its card at every island size.
    static let topProcessCount = 8
    @Published private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState

    private let host = mach_host_self()
    private var timer: Timer?
    private var subscribers = 0
    private var previousTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
    private var previousNet: (inBytes: UInt64, outBytes: UInt64, date: Date)?
    /// Only touched on `workQueue`.
    private var previousProcessTimes: [Int32: UInt64] = [:]
    private var previousProcessDate: Date?
    private let workQueue = DispatchQueue(label: "app.skydock.system-monitor", qos: .utility)
    private let historyLength = 60
    private lazy var timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(max(info.numer, 1)), UInt64(max(info.denom, 1)))
    }()

    func subscribe() {
        subscribers += 1
        guard subscribers == 1 else { return }
        sample()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.sample() }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func unsubscribe() {
        subscribers = max(0, subscribers - 1)
        guard subscribers == 0 else { return }
        timer?.invalidate()
        timer = nil
        // The process sampler reads and writes these on `workQueue`; clearing them from the main
        // thread raced with a sample still running there.
        workQueue.async { [weak self] in
            self?.previousProcessTimes.removeAll()
            self?.previousProcessDate = nil
        }
    }

    private func sample() {
        guard !isShowingDemo else { return }
        workQueue.async { [weak self] in
            guard let self else { return }
            let cpu = self.sampleCPU()
            let memory = self.sampleMemory()
            let pressure = Self.memoryPressureLevel()
            let net = self.sampleNetwork()
            let disk = Self.sampleDisk()
            let gpu = Self.sampleGPU()
            let processes = self.sampleProcesses()
            DispatchQueue.main.async {
                if let cpu {
                    self.cpu = cpu
                    self.cpuHistory = Array((self.cpuHistory + [cpu]).suffix(self.historyLength))
                }
                if let memory { self.memoryUsed = memory }
                self.memoryPressure = pressure
                if let net {
                    self.netIn = net.0
                    self.netOut = net.1
                    self.netHistory = Array((self.netHistory + [net.0 + net.1]).suffix(self.historyLength))
                }
                if let disk { self.diskFree = disk.0; self.diskTotal = disk.1 }
                self.gpu = gpu
                if let processes { self.topProcesses = processes }
                self.thermalState = ProcessInfo.processInfo.thermalState
            }
        }
    }

    // MARK: CPU

    private func sampleCPU() -> Double? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = (user: UInt64(info.cpu_ticks.0), system: UInt64(info.cpu_ticks.1),
                     idle: UInt64(info.cpu_ticks.2), nice: UInt64(info.cpu_ticks.3))
        defer { previousTicks = ticks }
        guard let prev = previousTicks else { return nil }
        let user = Double(ticks.user &- prev.user)
        let system = Double(ticks.system &- prev.system)
        let idle = Double(ticks.idle &- prev.idle)
        let nice = Double(ticks.nice &- prev.nice)
        let total = user + system + idle + nice
        guard total > 0 else { return nil }
        return min(1, max(0, (user + system + nice) / total))
    }

    // MARK: Memory

    private func sampleMemory() -> Double? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pageSize = Double(vm_kernel_page_size)
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        let wired = Double(stats.wire_count)
        let compressed = Double(stats.compressor_page_count)
        return max(0, (app + wired + compressed) * pageSize)
    }

    static func memoryPressureLevel() -> Int {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return Int(level)
    }

    // MARK: Network

    private func sampleNetwork() -> (Double, Double)? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
        defer { freeifaddrs(addresses) }
        var inBytes: UInt64 = 0, outBytes: UInt64 = 0
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let ifa = current.pointee
            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK), let data = ifa.ifa_data {
                let name = String(cString: ifa.ifa_name)
                if name.hasPrefix("en") || name.hasPrefix("pdp_ip") || name.hasPrefix("bridge") {
                    let stats = data.assumingMemoryBound(to: if_data.self).pointee
                    inBytes += UInt64(stats.ifi_ibytes)
                    outBytes += UInt64(stats.ifi_obytes)
                }
            }
            pointer = ifa.ifa_next
        }
        let now = Date()
        defer { previousNet = (inBytes, outBytes, now) }
        guard let prev = previousNet else { return nil }
        let dt = now.timeIntervalSince(prev.date)
        guard dt > 0 else { return nil }
        // 32-bit interface counters wrap at 4 GiB; treat a wrap as no data for this sample.
        let dIn = inBytes >= prev.inBytes ? Double(inBytes - prev.inBytes) : 0
        let dOut = outBytes >= prev.outBytes ? Double(outBytes - prev.outBytes) : 0
        return (dIn / dt, dOut / dt)
    }

    // MARK: Disk & GPU

    static func sampleDisk() -> (Double, Double)? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity else { return nil }
        let free = values.volumeAvailableCapacityForImportantUsage.map(Double.init) ?? 0
        return (free, Double(total))
    }

    static func sampleGPU() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        var service = IOIteratorNext(iterator)
        while service != 0 {
            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = properties?.takeRetainedValue() as? [String: Any],
               let stats = dict["PerformanceStatistics"] as? [String: Any],
               let utilization = (stats["Device Utilization %"] as? NSNumber)?.doubleValue {
                best = max(best ?? 0, utilization / 100)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return best
    }

    // MARK: Processes

    private func sampleProcesses() -> [ProcessUsage]? {
        let pids = ProcessList.allPIDs()
        let now = Date()
        var times: [Int32: UInt64] = [:]
        var usages: [ProcessUsage] = []
        let interval = previousProcessDate.map { now.timeIntervalSince($0) } ?? 0
        for pid in pids where pid > 0 {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            let total = (info.pti_total_user + info.pti_total_system) * timebase.numer / timebase.denom
            times[pid] = total
            if interval > 0, let prev = previousProcessTimes[pid], total >= prev {
                let cpu = Double(total - prev) / (interval * 1_000_000_000)
                if cpu > 0.005 {
                    usages.append(ProcessUsage(pid: pid, name: ProcessList.name(of: pid), cpu: cpu, memory: info.pti_resident_size))
                }
            }
        }
        previousProcessTimes = times
        previousProcessDate = now
        guard interval > 0 else { return nil }
        return Array(usages.sorted { $0.cpu > $1.cpu }.prefix(SystemMonitor.topProcessCount))
    }
}

/// libproc / sysctl helpers.
enum ProcessList {
    static func allPIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return [] }
        return Array(pids.prefix(Int(filled)))
    }

    static func name(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 1024)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        if length > 0 { return String(cString: buffer) }
        return path(of: pid).map { ($0 as NSString).lastPathComponent } ?? "pid \(pid)"
    }

    static func path(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    /// The process that started `pid`, or nil when it can't be read.
    static func parentPID(of pid: Int32) -> Int32? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(bitPattern: info.pbsi_ppid)
    }

    /// True when `pid` was started, directly or through its parents, by a process named `name`.
    static func descends(_ pid: Int32, from name: String, levels: Int = 8) -> Bool {
        var current = pid
        for _ in 0..<levels {
            guard let parent = parentPID(of: current), parent > 1, parent != current else { return false }
            if self.name(of: parent) == name { return true }
            current = parent
        }
        return false
    }

    /// Current working directory of a process (same user only).
    static func cwd(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    /// Command-line arguments via KERN_PROCARGS2 (same user only).
    static func arguments(of pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = 4
        // Skip the executable path and its padding.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var args: [String] = []
        while index < size, args.count < Int(argc) {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return args
    }

    static func terminate(_ pid: Int32, force: Bool = false) -> Bool {
        kill(pid, force ? SIGKILL : SIGTERM) == 0
    }
}

// MARK: - Battery

struct BatteryState: Equatable {
    var level: Double
    var isCharging: Bool
    var onAC: Bool
    var isCharged: Bool
    var minutesRemaining: Int?
    var lowPowerMode: Bool
}

/// Battery and power-source changes via IOKit notifications (no polling).
final class BatteryMonitor: ObservableObject {
    /// Set by `loadDemo()` for snapshot rendering, where live updates would replace the demo
    /// data with this Mac's own (its processes, disk, battery, meetings).
    var isShowingDemo = false
    @Published private(set) var state: BatteryState?
    @Published private(set) var cycleCount: Int?
    @Published private(set) var health: Double?

    private let activities: ActivityCenter
    private let settings: SettingsStore
    private var runLoopSource: CFRunLoopSource?
    private var lowWarned = false
    private var criticalWarned = false
    private var hasBaseline = false

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
    }

    deinit {
        // The power-source callback holds this object unretained.
        if let source = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    var hasBattery: Bool { state != nil }

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { monitor.update() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.update()
        }
        update()
        refreshHealth()
    }

    func refreshHealth() {
        guard !isShowingDemo else { return }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = properties?.takeRetainedValue() as? [String: Any] else { return }
        cycleCount = (dict["CycleCount"] as? NSNumber)?.intValue
        let design = (dict["DesignCapacity"] as? NSNumber)?.doubleValue ?? 0
        let maxCapacity = (dict["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
            ?? (dict["NominalChargeCapacity"] as? NSNumber)?.doubleValue
            ?? (dict["MaxCapacity"] as? NSNumber)?.doubleValue ?? 0
        if design > 0, maxCapacity > 100 { health = min(1, maxCapacity / design) }
    }

    func update() {
        guard !isShowingDemo else { return }
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            state = nil
            return
        }
        var found: BatteryState?
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  (description["Type"] as? String) == "InternalBattery" else { continue }
            let current = (description["Current Capacity"] as? NSNumber)?.doubleValue ?? 0
            let max = (description["Max Capacity"] as? NSNumber)?.doubleValue ?? 100
            let onAC = (description["Power Source State"] as? String) == "AC Power"
            let charging = (description["Is Charging"] as? Bool) ?? false
            let charged = (description["Is Charged"] as? Bool) ?? false
            let toEmpty = (description["Time to Empty"] as? NSNumber)?.intValue
            let toFull = (description["Time to Full Charge"] as? NSNumber)?.intValue
            let remaining = charging ? toFull : toEmpty
            found = BatteryState(level: max > 0 ? current / max : 0, isCharging: charging, onAC: onAC, isCharged: charged,
                                 minutesRemaining: (remaining ?? -1) > 0 ? remaining : nil,
                                 lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        }
        let previous = state
        state = found
        guard let found else { return }
        defer { hasBaseline = true }
        guard hasBaseline else { return }
        announceTransitions(from: previous, to: found)
    }

    private func announceTransitions(from old: BatteryState?, to new: BatteryState) {
        let percent = Int((new.level * 100).rounded())
        let color: Color = new.level <= 0.2 ? .failure : .success
        if let old, !old.onAC, new.onAC {
            activities.set(LiveActivity(id: "power", kind: .charging,
                                        leading: .symbol("bolt.fill", .success),
                                        trailing: .text("\(percent)%", color),
                                        title: "Charging", tab: .system), lifetime: 3.5)
            Feedback.haptic(settings.prefs.hapticFeedback)
            lowWarned = false
            criticalWarned = false
        } else if let old, old.onAC, !new.onAC {
            activities.set(LiveActivity(id: "power", kind: .charging,
                                        leading: .symbol("battery.100", .white),
                                        trailing: .text("\(percent)%", .white),
                                        title: "On Battery", tab: .system), lifetime: 2.5)
        }
        // Low-battery alerts belong to Battery & Charging, and go quiet with it.
        guard !new.onAC, settings.prefs.isActivityEnabled(.charging) else { return }
        let threshold = Double(settings.prefs.lowBatteryThreshold) / 100
        if new.level <= 0.1, !criticalWarned {
            criticalWarned = true
            activities.post(Banner(key: "battery", leading: .symbol("battery.0", .failure), title: "Battery critically low",
                                   body: "\(percent)% remaining — plug in soon", style: .error, duration: 8))
            Feedback.sound("Basso", enabled: settings.prefs.soundEffects)
        } else if new.level <= threshold, !lowWarned {
            lowWarned = true
            activities.post(Banner(key: "battery", leading: .symbol("battery.25", .warning), title: "Low battery",
                                   body: "\(percent)%" + (new.minutesRemaining.map { " · \(Format.duration(Double($0 * 60))) left" } ?? ""),
                                   style: .warning, duration: 6))
        }
    }
}

// MARK: - Demo data (snapshot rendering only)

extension SystemMonitor {
    func loadDemo() {
        isShowingDemo = true
        cpu = 0.34
        cpuHistory = (0..<60).map { (i: Int) -> Double in
            let wave: Double = 0.15 * sin(Double(i) / 5)
            let jitter: Double = Double(i % 7) / 70
            return 0.2 + wave + jitter
        }
        memoryTotal = 32 * 1_073_741_824
        memoryUsed = 21.4 * 1_073_741_824
        memoryPressure = 1
        gpu = 0.18
        netIn = 2_400_000
        netOut = 310_000
        netHistory = (0..<60).map { (i: Int) -> Double in
            let wave: Double = 900_000 * sin(Double(i) / 4)
            let jitter: Double = Double(i % 5) * 120_000
            return 1_000_000 + wave + jitter
        }
        diskTotal = 994 * 1_000_000_000
        diskFree = 312 * 1_000_000_000
        topProcesses = [
            ProcessUsage(pid: 812, name: "Xcode", cpu: 0.92, memory: 2_400_000_000),
            ProcessUsage(pid: 4312, name: "node", cpu: 0.41, memory: 600_000_000),
            ProcessUsage(pid: 377, name: "WindowServer", cpu: 0.22, memory: 300_000_000),
            ProcessUsage(pid: 1201, name: "Safari", cpu: 0.12, memory: 900_000_000),
            ProcessUsage(pid: 902, name: "postgres", cpu: 0.04, memory: 120_000_000),
            ProcessUsage(pid: 2210, name: "Slack", cpu: 0.03, memory: 450_000_000),
            ProcessUsage(pid: 655, name: "Finder", cpu: 0.02, memory: 180_000_000),
            ProcessUsage(pid: 3304, name: "Music", cpu: 0.01, memory: 210_000_000),
        ]
    }
}

extension BatteryMonitor {
    /// Plays the "Charging" activity (plugged in) or the "Low battery" banner with demo values.
    func demoPowerEvent(pluggedIn: Bool, level: Double) {
        let onBattery = BatteryState(level: level, isCharging: false, onAC: false, isCharged: false,
                                     minutesRemaining: 42, lowPowerMode: false)
        if pluggedIn {
            announceTransitions(from: onBattery, to: BatteryState(level: level, isCharging: true, onAC: true, isCharged: false,
                                                                 minutesRemaining: nil, lowPowerMode: false))
        } else {
            lowWarned = false
            criticalWarned = false
            announceTransitions(from: onBattery, to: onBattery)
        }
    }

    func loadDemo() {
        isShowingDemo = true
        state = BatteryState(level: 0.82, isCharging: true, onAC: true, isCharged: false, minutesRemaining: 38, lowPowerMode: false)
        health = 0.96
        cycleCount = 142
    }
}
