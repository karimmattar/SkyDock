import AppKit
import SwiftUI
import SkyDockKit

/// Lightweight system monitor. Sampling only runs while this tab is visible.
struct SystemTab: View {
    @ObservedObject var system: SystemMonitor
    @ObservedObject var battery: BatteryMonitor

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    StatTile(title: "CPU", symbol: "cpu", value: Format.percent(system.cpu), tint: color(for: system.cpu)) {
                        Sparkline(values: system.cpuHistory, color: color(for: system.cpu), maxValue: 1)
                    }
                    StatTile(title: "Memory", symbol: "memorychip", value: Format.percent(memoryFraction), tint: pressureColor,
                             caption: "\(Format.bytes(system.memoryUsed)) of \(Format.bytes(system.memoryTotal))") {
                        LevelBar(value: memoryFraction, color: pressureColor).frame(height: 5)
                    }
                    StatTile(title: "GPU", symbol: "square.stack.3d.up", value: system.gpu.map(Format.percent) ?? "—",
                             tint: color(for: system.gpu ?? 0), caption: thermalText) {
                        LevelBar(value: system.gpu ?? 0, color: color(for: system.gpu ?? 0)).frame(height: 5)
                    }
                }
                HStack(spacing: 8) {
                    StatTile(title: "Network", symbol: "arrow.up.arrow.down", value: "↓ " + Format.rate(system.netIn),
                             tint: DockTab.system.tint, caption: "↑ " + Format.rate(system.netOut)) {
                        Sparkline(values: system.netHistory, color: DockTab.system.tint)
                    }
                    StatTile(title: "Disk", symbol: "internaldrive", value: Format.bytes(system.diskFree) + " free",
                             tint: diskColor, caption: system.diskTotal > 0 ? "of \(Format.bytes(system.diskTotal))" : nil) {
                        LevelBar(value: diskFraction, color: diskColor).frame(height: 5)
                    }
                    batteryTile
                }
            }
            .frame(maxWidth: .infinity)
            processes.frame(width: 210)
        }
        .onAppear {
            system.subscribe()
            battery.refreshHealth()
        }
        .onDisappear { system.unsubscribe() }
    }

    private var memoryFraction: Double { system.memoryTotal > 0 ? system.memoryUsed / system.memoryTotal : 0 }
    private var diskFraction: Double { system.diskTotal > 0 ? 1 - system.diskFree / system.diskTotal : 0 }

    private var pressureColor: Color {
        switch system.memoryPressure {
        case 4...: return .failure
        case 2...3: return .warning
        default: return .success
        }
    }

    private var diskColor: Color { diskFraction > 0.92 ? .failure : (diskFraction > 0.8 ? .warning : DockTab.system.tint) }

    private var thermalText: String? {
        switch system.thermalState {
        case .nominal: return nil
        case .fair: return "Thermal: fair"
        case .serious: return "Thermal: throttling"
        case .critical: return "Thermal: critical"
        @unknown default: return nil
        }
    }

    private func color(for fraction: Double) -> Color {
        fraction > 0.85 ? .failure : (fraction > 0.6 ? .warning : .success)
    }

    @ViewBuilder
    private var batteryTile: some View {
        if let state = battery.state {
            StatTile(title: "Battery", symbol: state.isCharging ? "battery.100.bolt" : "battery.75", value: Format.percent(state.level),
                     tint: state.level <= 0.2 && !state.onAC ? .failure : .success,
                     caption: batteryCaption(state)) {
                LevelBar(value: state.level, color: state.level <= 0.2 && !state.onAC ? .failure : .success).frame(height: 5)
            }
        } else {
            StatTile(title: "Power", symbol: "powerplug", value: "AC", tint: .success, caption: "No battery") {
                EmptyView()
            }
        }
    }

    /// One short fact, so it fits the tile without being cut off: health first, then the
    /// cycle count, then the time left.
    private func batteryCaption(_ state: BatteryState) -> String {
        if let health = battery.health { return "Health \(Format.percent(health))" }
        if let cycles = battery.cycleCount { return "\(cycles) cycles" }
        if let minutes = state.minutesRemaining, minutes > 0 {
            return Format.duration(TimeInterval(minutes * 60)) + (state.isCharging ? " to full" : " left")
        }
        return ""
    }

    private var processes: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 5) {
                SectionLabel(title: "Top Processes", symbol: "list.bullet")
                if system.topProcesses.isEmpty {
                    Spacer()
                    SpinnerView(color: NSColor.white.withAlphaComponent(0.4)).frame(width: 14, height: 14).frame(maxWidth: .infinity)
                    Spacer()
                } else {
                    ForEach(system.topProcesses.prefix(SystemMonitor.topProcessCount)) { process in
                        ProcessRow(process: process)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

struct StatTile<Accessory: View>: View {
    let title: String
    let symbol: String
    let value: String
    let tint: Color
    var caption: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: DS.Space.xs) {
                Image(systemName: symbol).font(.caption.weight(.semibold))
                Text(title).font(.caption.weight(.semibold))
            }
            .foregroundStyle(Color.islandSecondary)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color.islandPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let caption, !caption.isEmpty {
                Text(caption).font(.caption).foregroundStyle(Color.islandTertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
            accessory().frame(maxHeight: 22)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .islandCard()
        .accessibilityElement(children: .combine)
    }
}

/// A top-process row. Quitting takes two clicks (the ⊗, then "Quit"), like stopping a
/// port in the Dev tab, so a stray click never ends someone's work.
struct ProcessRow: View {
    let process: ProcessUsage
    @State private var hovering = false
    @State private var confirmQuit = false

    var body: some View {
        HStack(spacing: 6) {
            Text(process.name)
                .font(.subheadline)
                .foregroundStyle(Color.islandPrimary)
                .lineLimit(1)
            Spacer(minLength: 2)
            if confirmQuit {
                PillButton(title: "Quit", tint: .failure, prominent: true) {
                    confirmQuit = false
                    _ = ProcessList.terminate(process.pid)
                }
                .help("Quit \(process.name) (pid \(process.pid))")
            } else if hovering {
                Button {
                    confirmQuit = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmQuit = false }
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(Color.failure)
                        .frame(minWidth: DS.Size.minHitTarget, minHeight: DS.Size.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Quit \(process.name) (pid \(process.pid))…")
                .accessibilityLabel("Quit \(process.name)")
            }
            Text(String(format: "%.0f%%", process.cpu * 100))
                .font(.system(.caption, design: .rounded).weight(.medium))
                .monospacedDigit()
                .foregroundStyle(process.cpu > 0.5 ? Color.warning : Color.islandSecondary)
                .frame(width: 36, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Quit shows on hover only: VoiceOver gets it as an action (it still asks first).
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: confirmQuit ? "Confirm Quit \(process.name)" : "Quit \(process.name)…") {
            if confirmQuit {
                confirmQuit = false
                _ = ProcessList.terminate(process.pid)
            } else {
                confirmQuit = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { confirmQuit = false }
            }
        }
    }
}
