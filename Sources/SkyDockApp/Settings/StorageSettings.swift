import AppKit
import SwiftUI
import SkyDockKit

// MARK: - Privacy & Data

/// Settings → Privacy & Data: what SkyDock may use on this Mac (permissions), what it keeps
/// here and what it added, with the ways to remove it all.
struct PrivacySettings: View {
    @ObservedObject var permissions: PermissionsCenter
    @ObservedObject var uninstaller: UninstallService
    @EnvironmentObject var settings: SettingsStore
    @State private var confirming: UninstallService.Mode?
    @State private var confirmingReset = false

    var body: some View {
        SettingsPage {
            SettingsGroup(title: "Permissions", footer: "Every permission is optional. SkyDock works without them; each one unlocks the feature described. To take one back, turn SkyDock off in System Settings → Privacy & Security.") {
                ForEach(PermissionKind.allCases) { kind in
                    let active = kind.uses(settings.prefs).filter(\.active).map(\.feature)
                    let unused = permissions.granted[kind] == true && active.isEmpty
                    PermissionRow(kind: kind,
                                  usedBy: kind == .automation ? [] : active,
                                  warning: unused ? "Nothing you have turned on uses this any more. You can switch it off in System Settings."
                                      : permissions.deniedNote(kind)) {
                        if unused {
                            Button("Open System Settings") { permissions.openSettings(kind) }
                        } else {
                            PermissionAccessControl(kind: kind, permissions: permissions)
                        }
                    }
                }
            }
            SettingsGroup(title: "Stored on this Mac",
                          footer: "Other accounts on this Mac can't read it. Nothing leaves this Mac except the optional update check, Spotify album art and, while SkyDock runs agents, what your agents and models send to their providers and the agents SkyDock downloads.") {
                if dataRows.isEmpty {
                    Text("Nothing stored yet.").foregroundStyle(.secondary)
                }
                ForEach(dataRows) { row in
                    SettingRow(title: row.title, subtitle: row.detail) {
                        Text(Format.bytes(Double(row.bytes))).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppPaths.supportDirectory]) }
                    Spacer()
                    Text("Total \(Format.bytes(Double(uninstaller.inventory.dataBytes)))")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            SettingsGroup(title: "Added to your Mac",
                          footer: "Removing SkyDock takes out only its own entries. Everything else in these files stays as it is.") {
                statusRow("Open at Login", uninstaller.loginItemEnabled ? "On" : "Off")
                statusRow("The skydock command", uninstaller.inventory.commandLineLinks.isEmpty
                          ? "Not installed" : uninstaller.inventory.commandLineLinks.joined(separator: ", "))
                // Turned on in Settings → AI → Agents → Terminal.
                statusRow("Coding-agent hooks", uninstaller.inventory.agentHooks.isEmpty
                          ? "None" : uninstaller.inventory.agentHooks.map(\.agent.displayName).joined(separator: ", "))
                statusRow("Shell setup", shellSummary)
            }
            SettingsGroup(title: "Settings") {
                HStack {
                    Button("Export…") { settings.exportSettings() }
                    Button("Import…") { settings.importSettings() }
                    Spacer()
                    Button("Reset to Defaults…", role: .destructive) { confirmingReset = true }
                        .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmingReset) {
                            Button("Reset Settings", role: .destructive) { settings.resetToDefaults() }
                        } message: {
                            Text("Every setting, shortcut and quick action goes back to how SkyDock came. Your clipboard history, notes and Shelf stay. To keep a copy of your settings, export them first.")
                        }
                }
            }
            SettingsGroup(title: "Erase and uninstall") {
                SettingRow(title: "Erase All Data",
                           subtitle: "Remove everything SkyDock stored and added, then start it fresh as if newly installed.") {
                    Button("Erase…") { confirming = .erase }
                }
                SettingRow(title: "Uninstall SkyDock",
                           subtitle: "Remove everything above and move SkyDock to the Trash.") {
                    Button("Uninstall…", role: .destructive) { confirming = .uninstall }
                }
            }
        }
        .onAppear {
            permissions.refresh()
            uninstaller.refresh()
        }
        // Permissions are read again whenever you come back from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
        .onReceive(uninstaller.$pendingRequest) { request in
            guard let request else { return }
            DispatchQueue.main.async {
                uninstaller.pendingRequest = nil
                confirming = request
            }
        }
        .sheet(item: $confirming) { mode in
            UninstallSheet(service: uninstaller, mode: mode) { confirming = nil }
        }
    }

    private struct DataRow: Identifiable {
        let id: String
        let title: String
        let detail: String
        let bytes: Int64
    }

    /// Caches, cookies, web data and window positions read better as one row.
    private var dataRows: [DataRow] {
        let home = uninstaller.home
        var rows: [DataRow] = []
        let groups: [(id: String, title: String, kinds: [Uninstaller.DataLocation.Kind])] = [
            ("appData", Uninstaller.DataLocation.Kind.appData.title, [.appData]),
            ("preferences", Uninstaller.DataLocation.Kind.preferences.title, [.preferences]),
            ("caches", "Caches and window positions", [.caches, .networkStorage, .webData, .windowState]),
            ("crashReports", Uninstaller.DataLocation.Kind.crashReports.title, [.crashReports]),
            ("agentHub", Uninstaller.DataLocation.Kind.agentHub.title, [.agentHub]),
            ("agentBackups", Uninstaller.DataLocation.Kind.agentBackups.title, [.agentBackups]),
        ]
        for group in groups {
            let locations = uninstaller.inventory.data.filter { group.kinds.contains($0.kind) }
            guard let first = locations.first else { continue }
            let path = Uninstaller.abbreviatingHome(first.path, home: home)
            let detail = locations.count == 1 ? path : "\(path) and \(locations.count - 1) more"
            rows.append(DataRow(id: group.id, title: group.title, detail: detail, bytes: locations.reduce(0) { $0 + $1.bytes }))
        }
        return rows
    }

    private var shellSummary: String {
        let setups = uninstaller.inventory.shellSetup
        guard !setups.isEmpty else { return "None" }
        return setups.map { Uninstaller.abbreviatingHome($0.path, home: uninstaller.home) }.joined(separator: ", ")
    }

    private func statusRow(_ title: String, _ value: String) -> some View {
        SettingRow(title: title) {
            Text(value).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }
}

// MARK: - Confirmation and progress

/// Asks before uninstalling or erasing, lists exactly what goes, then shows each step.
struct UninstallSheet: View {
    @ObservedObject var service: UninstallService
    let mode: UninstallService.Mode
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var started: Bool { service.phase != .idle }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            header
            if started {
                progress
            } else {
                contents
            }
            buttons
        }
        .padding(DS.Space.xl)
        .frame(width: 460)
        .capsuleButtons()
        .interactiveDismissDisabled(started)
        .animation(reduceMotion ? nil : DS.Motion.content, value: service.phase)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: DS.Space.l) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: mode == .uninstall ? "trash.circle.fill" : "arrow.counterclockwise.circle.fill")
                        .font(.system(size: 22))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(nsColor: .systemRed))  // both remove data: destructive
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(1))
                        .offset(x: 4, y: 4)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(title).font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var title: String {
        switch (mode, service.phase) {
        case (.uninstall, .idle): return "Uninstall SkyDock?"
        case (.erase, .idle): return "Erase all SkyDock data?"
        case (.uninstall, .review): return "SkyDock is almost gone"
        case (.erase, .review): return "SkyDock is almost reset"
        case (.uninstall, _): return "Uninstalling SkyDock…"
        case (.erase, _): return "Erasing SkyDock data…"
        }
    }

    private var message: String {
        switch (mode, service.phase) {
        case (.uninstall, .idle):
            return "SkyDock will quit, move itself to the Trash and remove everything it stored on or added to this Mac. This can't be undone."
        case (.erase, .idle):
            return "SkyDock will remove everything it stored on or added to this Mac, then restart as if newly installed. This can't be undone."
        case (_, .review):
            return "A few things need you. SkyDock deletes its data once it quits."
        case (.uninstall, _):
            return "SkyDock will quit when it's done and delete its data after it closes."
        case (.erase, _):
            return "SkyDock will restart when it's done."
        }
    }

    // MARK: What will be removed

    private var contents: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.s + 2) {
                ForEach(items, id: \.title) { item in
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.s + 2) {
                        Image(systemName: item.symbol)
                            .frame(width: 18)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                            if let detail = item.detail {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(2).truncationMode(.middle)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(DS.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle.continuous(DS.Radius.group).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle.continuous(DS.Radius.group).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))

            if !service.inventory.agentHooks.isEmpty || !service.inventory.shellSetup.isEmpty {
                Text(service.inventory.agentHooks.isEmpty
                     ? "Only SkyDock's own lines are taken out of your shell files."
                     : "Only SkyDock's own entries are taken out of your agent settings and shell files.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if mode == .uninstall, let blocker = service.trashBlocker {
                // Yellow marks it; the words stay in a readable color.
                Label {
                    Text(blocker).foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
                }
                .font(.caption)
            }
        }
    }

    private struct Item {
        let symbol: String
        let title: String
        let detail: String?
    }

    private var items: [Item] {
        let inventory = service.inventory
        let home = service.home
        func short(_ path: String) -> String { Uninstaller.abbreviatingHome(path, home: home) }
        var items: [Item] = []
        if !inventory.data.isEmpty {
            let hub = inventory.data.contains { $0.kind == .agentHub }
            let places = inventory.data.count == 1 ? "1 place" : "\(inventory.data.count) places"
            items.append(Item(symbol: "externaldrive",
                              title: hub ? "Clipboard history, shelf, notes, agent chats and settings" : "Clipboard history, shelf, notes and settings",
                              detail: "\(Format.bytes(Double(inventory.dataBytes))) in \(places), including caches"
                                + (hub ? ", crash reports and the agents SkyDock downloaded" : " and crash reports")))
        }
        if !inventory.agentHooks.isEmpty {
            let names = inventory.agentHooks.map(\.agent.displayName).joined(separator: " and ")
            items.append(Item(symbol: "sparkles", title: "Hooks in \(names)",
                              detail: inventory.agentHooks.map { short($0.path) }.joined(separator: ", ")))
        }
        if !inventory.shellSetup.isEmpty {
            items.append(Item(symbol: "terminal", title: "Shell setup lines",
                              detail: inventory.shellSetup.map { short($0.path) }.joined(separator: ", ")))
        }
        if !inventory.commandLineLinks.isEmpty {
            items.append(Item(symbol: "chevron.left.forwardslash.chevron.right", title: "The skydock command",
                              detail: inventory.commandLineLinks.joined(separator: ", ")))
        }
        if service.loginItemEnabled {
            items.append(Item(symbol: "power", title: "Open at Login", detail: nil))
        }
        items.append(Item(symbol: "lock.shield", title: "Privacy permissions",
                          detail: "Accessibility, Calendar and the others you allowed"))
        if mode == .uninstall {
            items.append(Item(symbol: "trash", title: "SkyDock", detail: "Moves from \(service.appLocation) to the Trash"))
        }
        return items
    }

    // MARK: Progress

    private var progress: some View {
        VStack(alignment: .leading, spacing: DS.Space.s + 2) {
            ForEach(UninstallService.Step.all(for: mode)) { step in
                let state = service.states[step] ?? .waiting
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s + 2) {
                    stateIcon(state).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title(for: mode))
                            .foregroundStyle(state == .waiting || state == .skipped
                                             ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
                        if case let .attention(note) = state {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        } else if state == .skipped {
                            Text("Nothing to remove").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(accessibilityValue(state))
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle.continuous(DS.Radius.group).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle.continuous(DS.Radius.group).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }

    @ViewBuilder
    private func stateIcon(_ state: UninstallService.StepState) -> some View {
        switch state {
        case .waiting:
            Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
        case .running:
            ProgressView().controlSize(.small)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.success)
        case .skipped:
            Image(systemName: "minus.circle").foregroundStyle(.tertiary)
        case .attention:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
        }
    }

    private func accessibilityValue(_ state: UninstallService.StepState) -> String {
        switch state {
        case .waiting: return "Waiting"
        case .running: return "In progress"
        case .done: return "Done"
        case .skipped: return "Nothing to remove"
        case let .attention(note): return "Needs attention. \(note)"
        }
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack {
            Spacer()
            switch service.phase {
            case .idle:
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button(mode == .uninstall ? "Uninstall" : "Erase", role: .destructive) { service.start(mode) }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(nsColor: .systemRed))
            case .running:
                Button(mode == .uninstall ? "Uninstalling…" : "Erasing…") {}
                    .disabled(true)
            case .review:
                Button(mode == .uninstall ? "Quit SkyDock" : "Restart SkyDock") { service.finish() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            case .finishing:
                Button(mode == .uninstall ? "Quitting…" : "Restarting…") {}
                    .disabled(true)
            }
        }
        .sheetButtonSize()
    }
}
