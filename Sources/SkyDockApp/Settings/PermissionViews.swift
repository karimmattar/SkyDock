import AppKit
import SwiftUI
import SkyDockKit

// Permission rows shared by Settings → Privacy & Data and the welcome tour, so both use the same
// words, the same status and the same way of asking.

extension PermissionKind {
    /// Tile color, in the spirit of System Settings.
    var tint: Color {
        switch self {
        case .accessibility: return Color(nsColor: .systemBlue)
        case .calendar: return FeatureArea.home.tint  // red is kept for errors
        case .reminders: return Color(nsColor: .systemOrange)
        case .camera: return Color(nsColor: .systemIndigo)
        case .screenRecording: return Color(nsColor: .systemTeal)
        case .automation: return Color(nsColor: .systemGray)
        }
    }

    /// Permissions worth offering before they're needed: the ones a feature you turned on
    /// uses straight away. Screen Recording and Automation are asked by macOS the first time
    /// you use something that needs them, so the tour doesn't push them up front.
    func isNeededNow(_ prefs: Preferences) -> Bool {
        guard self != .screenRecording, self != .automation else { return false }
        return uses(prefs).contains(where: \.active)
    }
}

extension AppServices {
    /// Asks for `kind` the way macOS expects: its own prompt where there is one, otherwise the
    /// right page of System Settings. Status is read again shortly after.
    func requestPermission(_ kind: PermissionKind) {
        switch kind {
        case .accessibility: permissions.requestAccessibility()
        case .calendar: calendar.requestCalendarAccess { [weak self] in self?.permissions.refresh() }
        case .reminders: calendar.requestRemindersAccess { [weak self] in self?.permissions.refresh() }
        case .camera: camera.requestAccess { [weak self] _ in self?.permissions.refresh() }
        case .screenRecording: permissions.requestScreenRecording()
        case .automation: permissions.openSettings(kind)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.permissions.refresh() }
    }
}

/// A permission's state, or the button that asks for it.
struct PermissionAccessControl: View {
    let kind: PermissionKind
    @ObservedObject var permissions: PermissionsCenter
    @EnvironmentObject var services: AppServices

    var body: some View {
        if kind == .automation {
            // macOS has no way to ask for Automation ahead of time, and no status to read.
            Button("Open System Settings") { permissions.openSettings(kind) }
        } else if permissions.granted[kind] == true {
            // Green tick, but the word in regular text: green text on white is hard to read.
            Label {
                Text("Allowed").foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.success)
            }
            .labelStyle(.titleAndIcon)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(kind.title): allowed")
        } else if permissions.denied.contains(kind) {
            // Turned down once: macOS won't show its prompt again, so "Allow…" would do nothing.
            Button("Open System Settings") { permissions.openSettings(kind) }
                .accessibilityLabel("Open System Settings to allow \(kind.title)")
        } else {
            Button("Allow…") { services.requestPermission(kind) }
                .accessibilityLabel("Allow \(kind.title)")
        }
    }
}

/// One permission: tile, name, what it's for, which features use it, and its control.
struct PermissionRow<Trailing: View>: View {
    let kind: PermissionKind
    var usedBy: [String] = []
    var warning: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            SettingsTile(symbol: kind.symbol, color: kind.tint, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                Text(kind.purpose)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let warning {
                    // Yellow marks it; the words stay in a readable color.
                    Label {
                        Text(warning).foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Color.warning)
                    }
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                } else if !usedBy.isEmpty {
                    Text("Used by " + usedBy.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: DS.Space.s)
            trailing()
        }
        .accessibilityElement(children: .contain)
    }
}
