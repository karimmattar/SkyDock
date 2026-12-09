import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import SkyDockKit

/// Owns the user's `Preferences` and persists every change.
final class SettingsStore: ObservableObject {
    static let defaultsKey = "SkyDock.preferences.v1"

    @Published var prefs: Preferences {
        didSet {
            guard prefs != oldValue else { return }
            scheduleSave()
        }
    }

    private let defaults: UserDefaults
    private var saveWorkItem: DispatchWorkItem?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey) {
            prefs = Preferences.decode(data)
        } else {
            prefs = Preferences()
        }
    }

    var accent: Color { prefs.accent.color }

    /// The island's motion for the chosen style; a short cross-fade when Reduce Motion is on.
    var animation: Animation { DS.Motion.island(prefs.animationStyle) }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        if let data = try? prefs.encoded() {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    // MARK: Import / export

    func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SkyDock Settings.json"
        panel.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try prefs.encoded(pretty: true).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Imports a settings file. Quick actions run commands, Shortcuts, apps or files when
    /// clicked, and a settings file can come from anyone, so new ones are listed and the person
    /// confirms before anything changes.
    func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= Preferences.maxImportBytes, let data = try? Data(contentsOf: url),
              var imported = Preferences.decodeForImport(data) else {
            let alert = NSAlert()
            alert.messageText = "“\(url.lastPathComponent)” can't be imported"
            alert.informativeText = "It isn't a SkyDock settings file, or it couldn't be read."
            alert.runModal()
            return
        }
        let newActions = prefs.quickActionsNeedingReview(in: imported)
        if !newActions.isEmpty, !confirmImport(of: newActions, from: url.lastPathComponent) { return }
        imported.onboardingCompleted = true
        prefs = imported
        saveNow()
    }

    /// Asks before importing quick actions. Cancel is the default button (Return), as Apple
    /// recommends when the other choice could do harm.
    private func confirmImport(of actions: [QuickAction], from fileName: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Import Quick Actions from “\(fileName)”?"
        let shown = actions.prefix(6).map { action in
            "• \(action.title) — \(action.kind.title): \(AgentHookParser.summarize(action.value, limit: 70))"
        }
        let more = actions.count > shown.count ? ["…and \(actions.count - shown.count) more"] : []
        alert.informativeText = "These settings add actions that run when you click them. "
            + "Only import settings you trust.\n\n" + (shown + more).joined(separator: "\n")
        let importButton = alert.addButton(withTitle: "Import")
        importButton.hasDestructiveAction = true
        importButton.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        return alert.runModal() == .alertFirstButtonReturn
    }

    func resetToDefaults() {
        var fresh = Preferences()
        fresh.onboardingCompleted = true
        prefs = fresh
        saveNow()
    }
}
