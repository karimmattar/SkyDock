import AppKit
import SwiftUI
import SkyDockKit

/// Developer hub: listening ports / dev servers, SSH hosts and keep-awake.
struct DevTab: View {
    @ObservedObject var ports: PortsService
    @ObservedObject var ssh: SSHService
    @ObservedObject var awake: KeepAwakeService
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        HStack(spacing: 12) {
            portsCard.frame(maxWidth: .infinity)
            VStack(spacing: 8) {
                sshCard
                AwakeCard(awake: awake)
                    .frame(height: 52)
            }
            .frame(width: 214)
        }
        .onAppear { ports.subscribe() }
        .onDisappear { ports.unsubscribe() }
    }

    private var portsCard: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(title: "Listening Ports", symbol: "network", trailing: AnyView(
                    HStack(spacing: 6) {
                        if ports.isScanning {
                            SpinnerView(color: NSColor.white.withAlphaComponent(0.5)).frame(width: 10, height: 10)
                        }
                        Button {
                            settings.prefs.showSystemPorts.toggle()
                        } label: {
                            Text(settings.prefs.showSystemPorts ? "All" : "Dev")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.islandFill))
                        }
                        .buttonStyle(.plain)
                        .help(settings.prefs.showSystemPorts ? "Showing all listeners — click to show dev servers only" : "Showing dev servers — click to include system services")
                        IconButton(symbol: "arrow.clockwise", size: 9.5, tint: .islandTertiary, help: "Rescan") { ports.refresh() }
                    }
                ))
                let entries = ports.visiblePorts
                if entries.isEmpty {
                    EmptyStateView(symbol: "bolt.horizontal.circle", title: ports.lastUpdated == nil ? "Scanning…" : "No dev servers running",
                                   message: "Start a dev server (npm run dev, rails s, python -m http.server…) and it appears here.")
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 2) {
                            ForEach(entries) { entry in
                                PortRow(entry: entry, ports: ports)
                            }
                        }
                    }
                    .scrollBounceDisabled()
                }
            }
        }
    }

    private var sshCard: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 5) {
                SectionLabel(title: "SSH Hosts", symbol: "server.rack", trailing: AnyView(
                    IconButton(symbol: "arrow.clockwise", size: 9.5, tint: .islandTertiary, help: "Reload ~/.ssh/config") { ssh.reload() }
                ))
                if ssh.hosts.isEmpty {
                    Text("Hosts from ~/.ssh/config appear here.")
                        .font(.caption)
                        .foregroundStyle(Color.islandTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 1) {
                            ForEach(ssh.hosts) { host in
                                SSHRow(host: host, ssh: ssh)
                            }
                        }
                        .padding(.bottom, 6)
                    }
                    .scrollBounceDisabled()
                    .scrollEdgeFade()
                }
            }
        }
    }
}

struct PortRow: View {
    let entry: PortEntry
    let ports: PortsService
    @State private var hovering = false
    @State private var confirmKill = false

    var body: some View {
        let port = entry.port
        HStack(spacing: 8) {
            // Exposed ports get a globe, not just a different color.
            Group {
                if port.isExposed {
                    Image(systemName: "globe").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.warning)
                } else {
                    Circle().fill(Color.success).frame(width: 6, height: 6)
                }
            }
            .frame(width: 10, height: 10)
            .help(port.isExposed ? "Reachable from your network (\(port.address))" : "Local only (\(port.address))")
            Text(verbatim: ":\(port.port)") // a port is an identifier: never "42,303"
                .font(.system(.callout, design: .monospaced).weight(.bold))
                .foregroundStyle(Color.islandPrimary)
                .frame(minWidth: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.project ?? port.command)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.islandPrimary)
                    .lineLimit(1)
                Text([port.serviceHint, entry.project == nil ? nil : port.command, "pid \(port.pid)"].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(Color.islandTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovering || confirmKill {
                HStack(spacing: 2) {
                    IconButton(symbol: "safari", size: 11, help: "Open http://localhost:\(port.port)") { ports.open(entry) }
                    IconButton(symbol: "doc.on.doc", size: 11, help: "Copy URL") { ports.copyURL(entry) }
                    if confirmKill {
                        PillButton(title: "Kill", tint: .failure, prominent: true) {
                            confirmKill = false
                            ports.kill(entry)
                        }
                    } else {
                        IconButton(symbol: "xmark.octagon", size: 11, tint: .failure.opacity(0.85), help: "Stop process \(port.pid)") {
                            confirmKill = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmKill = false }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Color.islandFill : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { ports.open(entry) }
        .animation(.easeOut(duration: 0.12), value: hovering)
        // The row's buttons only show on hover: VoiceOver gets them as actions, and the dot's
        // color is said in words.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Port \(port.port), \(entry.project ?? port.command)")
        .accessibilityValue(port.isExposed ? "Reachable from your network" : "Local only")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { ports.open(entry) }
        .accessibilityAction(named: "Copy URL") { ports.copyURL(entry) }
        .accessibilityAction(named: "Stop process \(port.pid)") { ports.kill(entry) }
    }
}

struct SSHRow: View {
    let host: SSHHost
    let ssh: SSHService
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal").font(.caption.weight(.semibold)).foregroundStyle(Color.islandTertiary)
            VStack(alignment: .leading, spacing: 0) {
                Text(host.alias).font(.subheadline.weight(.medium)).foregroundStyle(Color.islandPrimary).lineLimit(1)
                if !host.detail.isEmpty {
                    Text(host.detail).font(.caption).foregroundStyle(Color.islandTertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if hovering {
                IconButton(symbol: "doc.on.doc", size: 10, help: "Copy ssh command") { ssh.copyCommand(host) }
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Color.islandFill : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { ssh.connect(host) }
        .help("Connect to \(host.alias) in your terminal")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Connects in your terminal")
        .accessibilityAction { ssh.connect(host) }
        .accessibilityAction(named: "Copy ssh command") { ssh.copyCommand(host) }
    }
}

struct AwakeCard: View {
    @ObservedObject var awake: KeepAwakeService

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: awake.isActive ? "cup.and.saucer.fill" : "moon.zzz.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(awake.isActive ? DockTab.dev.tint : Color.islandSecondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text("Keep Awake").font(.callout.weight(.semibold)).foregroundStyle(Color.islandPrimary)
                Group {
                    if let until = awake.until, awake.isActive {
                        Text("Until \(until.formatted(date: .omitted, time: .shortened))")
                    } else {
                        Text(awake.isActive ? "Until turned off" : "Sleep allowed")
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .font(.caption)
                .foregroundStyle(Color.islandTertiary)
            }
            Spacer(minLength: 0)
            Menu {
                Button("Indefinitely") { awake.start() }
                Button("For 30 minutes") { awake.start(minutes: 30) }
                Button("For 1 hour") { awake.start(minutes: 60) }
                Button("For 2 hours") { awake.start(minutes: 120) }
                Button("For 4 hours") { awake.start(minutes: 240) }
                if awake.isActive {
                    Divider()
                    Button("Turn Off") { awake.stop() }
                }
            } label: {
                Image(systemName: "chevron.down").font(.caption.weight(.bold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Keep awake for…")
            .accessibilityLabel("Keep awake for")
            Toggle("Keep Awake", isOn: Binding(get: { awake.isActive }, set: { $0 ? awake.start() : awake.stop() }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .tint(DockTab.dev.tint)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .islandCard()
    }
}
