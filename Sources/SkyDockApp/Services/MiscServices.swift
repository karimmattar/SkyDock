import AVFoundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import EventKit
import ServiceManagement
import SwiftUI
import SkyDockKit

// MARK: - Camera mirror

final class CameraService: ObservableObject {
    @Published private(set) var authorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    @Published private(set) var running = false
    @Published private(set) var unavailable = false

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.skydock.camera")
    private var configured = false
    /// Whether the Mirror tab still wants the camera (main thread). The permission prompt can
    /// outlast the tab: if the island closes while macOS asks, clicking Allow must not turn the
    /// camera on with nothing showing it.
    private var wanted = false

    func start() {
        wanted = true
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authorized = true
            run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.authorized = granted
                    if granted, self.wanted { self.run() }
                }
            }
        default:
            authorized = false
        }
    }

    /// Asks for camera access without turning the camera on (used by Settings → Privacy & Data).
    func requestAccess(completion: @escaping (Bool) -> Void = { _ in }) {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined else {
            completion(AVCaptureDevice.authorizationStatus(for: .video) == .authorized)
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                self?.authorized = granted
                completion(granted)
            }
        }
    }

    private func run() {
        queue.async { [weak self] in
            guard let self else { return }
            if !self.configured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .medium
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device), self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async { self.unavailable = true }
                    return
                }
                self.session.addInput(input)
                self.session.commitConfiguration()
                self.configured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { self.running = true }
        }
    }

    func stop() {
        wanted = false
        queue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
            DispatchQueue.main.async { self.running = false }
        }
    }
}

// MARK: - Quick actions

final class QuickActionsService: ObservableObject {
    @Published private(set) var running: Set<UUID> = []

    private let activities: ActivityCenter
    private let settings: SettingsStore

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
    }

    func perform(_ action: QuickAction) {
        let value = action.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        switch action.kind {
        case .openApp:
            if value.contains("/") {
                let url = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: value) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } else {
                // Accept app names ("Xcode") too.
                let candidates = ["/Applications/\(value).app", "/System/Applications/\(value).app",
                                  "/System/Applications/Utilities/\(value).app", NSHomeDirectory() + "/Applications/\(value).app"]
                if let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
                } else {
                    fail(action, "No app named “\(value)”")
                }
            }
        case .openURL:
            guard let url = URL(string: value), url.scheme != nil else { return fail(action, "Invalid URL") }
            NSWorkspace.shared.open(url)
        case .openFolder:
            let path = (value as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { return fail(action, "Folder not found") }
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        case .shell:
            runShell(action, command: value)
        case .shortcut:
            runShell(action, command: "/usr/bin/shortcuts run " + Format.shellQuoted(value))
        }
    }

    private func runShell(_ action: QuickAction, command: String) {
        guard !running.contains(action.id) else { return }
        running.insert(action.id)
        let activityID = "action:\(action.id.uuidString)"
        activities.set(LiveActivity(id: activityID, kind: .task, leading: .symbol(action.symbol, DockTab.actions.tint),
                                    trailing: .spinner(DockTab.actions.tint), title: action.title, tab: .actions))
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Shell.runInLoginShell(command, timeout: 600)
            DispatchQueue.main.async {
                guard let self else { return }
                self.running.remove(action.id)
                self.activities.remove(id: activityID)
                let elapsed = Date().timeIntervalSince(started)
                let output = (result.succeeded ? result.stdout : (result.stderr.isEmpty ? result.stdout : result.stderr))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard action.showOutput || !result.succeeded else { return }
                self.activities.post(Banner(key: activityID,
                                            leading: .symbol(result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill",
                                                             result.succeeded ? .success : .failure),
                                            title: result.succeeded ? "\(action.title) done" : "\(action.title) failed (\(result.status))",
                                            body: output.isEmpty ? Format.duration(elapsed) : Format.summarize(output, limit: 120),
                                            style: result.succeeded ? .success : .error, duration: result.succeeded ? 4 : 8))
            }
        }
    }

    private func fail(_ action: QuickAction, _ message: String) {
        activities.post(Banner(leading: .symbol("exclamationmark.triangle.fill", .warning), title: action.title,
                               body: message, style: .warning))
    }
}

// MARK: - Notes

final class NotesStore: ObservableObject {
    @Published var text: String {
        didSet { scheduleSave() }
    }

    private let url = AppPaths.file("notes.md")
    private var saveWorkItem: DispatchWorkItem?
    private let activities: ActivityCenter

    init(activities: ActivityCenter) {
        self.activities = activities
        text = (try? String(contentsOf: AppPaths.file("notes.md"), encoding: .utf8)) ?? ""
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    func saveNow() {
        saveWorkItem?.cancel()
        do {
            try AppPaths.writePrivately(Data(text.utf8), to: url)
            activities.saveSucceeded("your notes")
        } catch {
            activities.saveFailed("your notes", error)
        }
    }
}

// MARK: - Permissions

enum PermissionKind: String, CaseIterable, Identifiable {
    case accessibility, calendar, reminders, camera, screenRecording, automation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .calendar: return "Calendars"
        case .reminders: return "Reminders"
        case .camera: return "Camera"
        case .screenRecording: return "Screen Recording"
        case .automation: return "Automation"
        }
    }

    var purpose: String {
        switch self {
        case .accessibility: return "Lets SkyDock replace the volume and brightness display, and paste clipboard items for you."
        case .calendar: return "Shows today's meetings, with one-click join buttons."
        case .reminders: return "Shows reminders due today, so you can tick them off."
        case .camera: return "Shows your camera in the Mirror tab, only while the tab is open."
        case .screenRecording: return "Copies text and scans QR codes from part of the screen, only when you ask."
        case .automation: return "Controls Music and Spotify, switches Dark Mode and empties the Trash. macOS asks the first time."
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: return "accessibility"
        case .calendar: return "calendar"
        case .reminders: return "checklist"
        case .camera: return "camera.fill"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .automation: return "gearshape.2.fill"
        }
    }

    /// The features that use this permission, and whether each is turned on, so Settings can
    /// say what a permission is for and point out one that nothing uses any more.
    func uses(_ prefs: Preferences) -> [(feature: String, active: Bool)] {
        let tabs = prefs.visibleTabs
        switch self {
        case .accessibility:
            return [("System HUD replacement", prefs.replaceSystemHUD),
                    ("Paste clipboard items", prefs.clipboardPasteOnSelect),
                    ("Paste as plain text", prefs.plainPasteHotkeyEnabled),
                    ("Selected text in Quick Ask", prefs.agentHubEnabled && prefs.quickAskHotkeyEnabled)]
        case .calendar:
            return [("Meetings on Home", tabs.contains(.home) || prefs.isActivityEnabled(.meeting))]
        case .reminders:
            return [("Reminders on Home", tabs.contains(.home))]
        case .camera:
            return [("Mirror tab", tabs.contains(.mirror))]
        case .screenRecording:
            return [("Text and QR codes from the screen", prefs.commandBarHotkeyEnabled || tabs.contains(.actions))]
        case .automation:
            return [("Media controls fallback", true), ("Dark mode and Empty Trash actions", true)]
        }
    }

    var settingsURL: URL? {
        let anchor: String
        switch self {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .calendar: anchor = "Privacy_Calendars"
        case .reminders: anchor = "Privacy_Reminders"
        case .camera: anchor = "Privacy_Camera"
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .automation: anchor = "Privacy_Automation"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }

    /// The permission's service name for `tccutil`.
    var tccService: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .calendar: return "Calendar"
        case .reminders: return "Reminders"
        case .camera: return "Camera"
        case .screenRecording: return "ScreenCapture"
        case .automation: return "AppleEvents"
        }
    }
}

final class PermissionsCenter: ObservableObject {
    @Published private(set) var granted: [PermissionKind: Bool] = [:]
    /// Permissions you turned down when macOS asked. macOS asks only once, so asking again does
    /// nothing: the switch is in System Settings now.
    @Published private(set) var denied: Set<PermissionKind> = []
    /// Watches for the Accessibility switch after a request; see `requestAccessibility()`.
    private var accessibilityWatch: Timer?
    /// Snapshot rendering shows a fixed state, the same on every Mac.
    private var isShowingDemo = false

    func loadDemo(_ state: [PermissionKind: Bool]) {
        isShowingDemo = true
        granted = state
        denied = []
    }

    func refresh() {
        guard !isShowingDemo else { return }
        granted[.accessibility] = AXIsProcessTrusted()
        granted[.calendar] = CalendarService.isAuthorized(EKEventStore.authorizationStatus(for: .event))
        granted[.reminders] = CalendarService.isAuthorized(EKEventStore.authorizationStatus(for: .reminder))
        granted[.camera] = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        granted[.screenRecording] = CGPreflightScreenCaptureAccess()

        func refused(_ status: EKAuthorizationStatus) -> Bool { status == .denied || status == .restricted }
        let camera = AVCaptureDevice.authorizationStatus(for: .video)
        var refusedNow: Set<PermissionKind> = []
        if refused(EKEventStore.authorizationStatus(for: .event)) { refusedNow.insert(.calendar) }
        if refused(EKEventStore.authorizationStatus(for: .reminder)) { refusedNow.insert(.reminders) }
        if camera == .denied || camera == .restricted { refusedNow.insert(.camera) }
        if refusedNow != denied { denied = refusedNow }
    }

    /// What to tell someone who turned `kind` down earlier, or nil.
    func deniedNote(_ kind: PermissionKind) -> String? {
        guard denied.contains(kind), granted[kind] != true else { return nil }
        return "You chose Don't Allow, so macOS won't ask again. Switch SkyDock on in System Settings."
    }

    func requestAccessibility() {
        // "AXTrustedCheckOptionPrompt" == kAXTrustedCheckOptionPrompt (whose Swift import differs across SDKs).
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        openSettings(.accessibility)
        watchForAccessibilityGrant()
    }

    /// macOS shows its prompt the first time; after that, System Settings is where to switch it
    /// on. A new grant counts only once SkyDock is reopened, which macOS offers to do.
    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() { openSettings(.screenRecording) }
    }

    // MARK: Permissions left over from another signature
    //
    // macOS saves Accessibility, Screen Recording and Automation against the app's code
    // signature (its designated requirement). A build signed with a certificate keeps the
    // same one across updates, but an ad hoc signature (no certificate) is just a hash of the
    // code, so each build is a stranger to the permissions given to the one before: System
    // Settings still shows SkyDock switched on, macOS refuses it, and while that entry exists
    // macOS won't ask again. Removing SkyDock's own entries (never another app's) makes macOS
    // ask afresh.

    private static let lastSignatureKey = "permissions.lastSignature"

    /// The first time SkyDock runs with a new signature, removes its entries that can no longer
    /// work, so System Settings shows the truth and the next request asks again.
    func clearLeftoversAfterUpdate() {
        guard !isShowingDemo, Bundle.main.bundleIdentifier != nil,
              let signature = CodeSignature.designatedRequirement() else { return }
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Self.lastSignatureKey) != signature else { return }
        // Once per signature, even if tccutil fails: retrying on every launch could remove a
        // permission given since.
        defaults.set(signature, forKey: Self.lastSignatureKey)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // Entries saved before belong to another signature. A permission that does work
            // (the same build reinstalled) stays; Automation has no such check, so it's cleared.
            Self.removeEntry(.automation)
            if !AXIsProcessTrusted() { Self.removeEntry(.accessibility) }
            if !CGPreflightScreenCaptureAccess() { Self.removeEntry(.screenRecording) }
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    /// Removes SkyDock's own entry for `kind`.
    private static func removeEntry(_ kind: PermissionKind) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let result = Shell.run("/usr/bin/tccutil", ["reset", kind.tccService, id], timeout: 5)
        if !result.succeeded {
            Log.app.error("tccutil reset \(kind.tccService, privacy: .public) failed: \(result.stderr, privacy: .public)")
        }
    }

    /// macOS sends no event when the user flips SkyDock on in System Settings, and SkyDock
    /// (an accessory app) may never become active again to trigger a refresh. So for a few
    /// minutes after asking, check every 2 s; features that need Accessibility (the HUD key
    /// tap) then start without a relaunch.
    private func watchForAccessibilityGrant() {
        accessibilityWatch?.invalidate()
        let deadline = Date().addingTimeInterval(180)
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let trusted = AXIsProcessTrusted()
            if trusted != self.granted[.accessibility] { self.refresh() }
            if trusted || Date() > deadline {
                timer.invalidate()
                self.accessibilityWatch = nil
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        accessibilityWatch = timer
    }

    func openSettings(_ kind: PermissionKind) {
        if let url = kind.settingsURL { NSWorkspace.shared.open(url) }
    }
}

// MARK: - Launch at login

enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    /// Turns launch at login on or off. Returns what to tell the person, if anything: the
    /// error, or where to approve SkyDock when macOS wants them to confirm it.
    static func set(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // register() also throws when the login item was switched off in System Settings.
            return requiresApproval ? approvalHint : error.localizedDescription
        }
        return requiresApproval ? approvalHint : nil
    }

    private static var approvalHint: String {
        "Approve SkyDock in System Settings → General → Login Items."
    }
}

// MARK: - Global hotkeys (Carbon; no permissions required)

final class HotkeyManager {
    enum Action: UInt32 {
        case toggle = 1
        case clipboard = 2
        case commandBar = 3
        case plainPaste = 4
        // The approval card's answers: registered only while the card shows.
        case allowOnce = 5
        case allowSession = 6
        case deny = 7
        case quickAsk = 8
    }

    var handler: ((Action) -> Void)?
    /// Called with an automation's id when its keyboard shortcut is pressed.
    var automationHandler: ((String) -> Void)?
    private var refs: [Action: EventHotKeyRef] = [:]
    private var automationRefs: [UInt32: (ref: EventHotKeyRef, automationID: String)] = [:]
    private static let firstAutomationID: UInt32 = 100
    private var eventHandler: EventHandlerRef?
    private static let signature: OSType = 0x534B_444B // "SKDK"

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == HotkeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(context).takeUnretainedValue()
            let id = hotKeyID.id
            if let action = HotkeyManager.Action(rawValue: id) {
                DispatchQueue.main.async { manager.handler?(action) }
                return noErr
            }
            guard id >= HotkeyManager.firstAutomationID else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async {
                if let automationID = manager.automationRefs[id]?.automationID { manager.automationHandler?(automationID) }
            }
            return noErr
        }, 1, &spec, context, &eventHandler)
    }

    deinit {
        // The Carbon handler holds this object unretained: remove it and every registration.
        if let eventHandler { RemoveEventHandler(eventHandler) }
        refs.values.forEach { UnregisterEventHotKey($0) }
        automationRefs.values.forEach { UnregisterEventHotKey($0.ref) }
    }

    func register(_ action: Action, combo: KeyCombo?) {
        if let ref = refs[action] {
            UnregisterEventHotKey(ref)
            refs[action] = nil
        }
        guard let combo, combo.isValid else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[action] = ref
        } else {
            Log.app.error("Hotkey \(combo.displayString) could not be registered (\(status)) — probably in use by another app")
        }
    }

    /// Replaces the automations' shortcuts. Returns the ids whose shortcut couldn't be registered.
    @discardableResult
    func registerAutomations(_ shortcuts: [(automationID: String, combo: KeyCombo)]) -> [String] {
        for entry in automationRefs.values { UnregisterEventHotKey(entry.ref) }
        automationRefs.removeAll()
        var failed: [String] = []
        for (offset, shortcut) in shortcuts.enumerated() where shortcut.combo.isValid {
            let number = Self.firstAutomationID + UInt32(offset)
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: number)
            let status = RegisterEventHotKey(shortcut.combo.keyCode, shortcut.combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                automationRefs[number] = (ref, shortcut.automationID)
            } else {
                failed.append(shortcut.automationID)
                Log.app.error("Automation shortcut \(shortcut.combo.displayString) could not be registered (\(status))")
            }
        }
        return failed
    }
}

// MARK: - Update checker (GitHub Releases; no telemetry)

/// Asks GitHub for SkyDock's latest release at most once a day (and when someone clicks
/// Check Now). Sends no identifiers beyond the version in the User-Agent; parsing and the
/// checks on the answer live in `ReleaseInfo` (SkyDockKit) so they are unit-tested.
final class UpdateChecker: ObservableObject {
    @Published private(set) var latest: ReleaseInfo?
    @Published private(set) var lastChecked: Date?
    @Published private(set) var status: String?

    private static let lastCheckKey = "SkyDock.lastUpdateCheck"
    private static let checkInterval: TimeInterval = 86_400

    var latestVersion: String? { latest?.tag }
    /// The release page; only ever a page inside `SkyDockInfo.releasesURL`.
    var releaseURL: URL? { latest?.pageURL }
    var updateAvailable: Bool { latest?.isNewer(than: SkyDockInfo.version) ?? false }

    func checkIfDue(enabled: Bool) {
        guard enabled else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        guard Date().timeIntervalSince1970 - last > Self.checkInterval else { return }
        check(userInitiated: false)
    }

    /// How a check ended, so callers can tell "up to date" apart from "couldn't check".
    enum Outcome { case updateAvailable, upToDate, failed }

    func check(userInitiated: Bool, completion: ((Outcome) -> Void)? = nil) {
        guard let url = URL(string: SkyDockInfo.releasesAPI) else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SkyDock/\(SkyDockInfo.version)", forHTTPHeaderField: "User-Agent")
        status = "Checking…"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        session.dataTask(with: request) { [weak self] data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let release = (error == nil && code == 200) ? data.flatMap { ReleaseInfo.parse($0) } : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastChecked = Date()
                // Count the day's check as done only once GitHub answered; offline, try again later.
                if release != nil || code == 404 {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
                }
                guard let release else {
                    self.status = code == 404 ? "No public releases found" : "Couldn't reach GitHub"
                    completion?(.failed)
                    return
                }
                self.latest = release
                self.status = self.updateAvailable ? "Version \(release.tag) is available" : "You're up to date"
                completion?(self.updateAvailable ? .updateAvailable : .upToDate)
            }
        }.resume()
        session.finishTasksAndInvalidate()
    }
}

// MARK: - Command-line tool installer

enum CLIInstaller {
    static let systemPath = "/usr/local/bin/skydock"
    static let userPath = NSHomeDirectory() + "/.local/bin/skydock"

    static var installedPath: String? {
        for path in [systemPath, "/opt/homebrew/bin/skydock", userPath] {
            if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: path), dest.hasSuffix("Helpers/skydock") {
                return path
            }
        }
        return nil
    }

    /// Symlinks the bundled CLI into /usr/local/bin (asks for an admin password if needed),
    /// falling back to ~/.local/bin.
    static func install() -> (success: Bool, message: String) {
        guard let cli = AppPaths.bundledCLI?.path else { return (false, "The CLI is missing from the app bundle.") }
        let fm = FileManager.default
        // Only ever replace our own link, never an unrelated file that happens to share the name.
        func isFreeOrOurs(_ path: String) -> Bool {
            let link = try? fm.destinationOfSymbolicLink(atPath: path)
            if let link { return link.hasSuffix("Helpers/skydock") }
            return !fm.fileExists(atPath: path)
        }
        guard isFreeOrOurs(systemPath) else {
            return (false, "\(systemPath) already exists and isn't SkyDock's. Remove it, then try again.")
        }
        // Try without privileges first.
        if (try? fm.createDirectory(atPath: "/usr/local/bin", withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: "/usr/local/bin") {
            try? fm.removeItem(atPath: systemPath)
            if (try? fm.createSymbolicLink(atPath: systemPath, withDestinationPath: cli)) != nil {
                return (true, "Installed at \(systemPath)")
            }
        }
        let quoted = Format.shellQuoted(cli).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"mkdir -p /usr/local/bin && ln -sf \(quoted) /usr/local/bin/skydock\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        if error == nil { return (true, "Installed at \(systemPath)") }
        // Fallback: per-user bin directory (no password).
        let dir = (userPath as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard isFreeOrOurs(userPath) else {
            return (false, "\(userPath) already exists and isn't SkyDock's. Remove it, then try again.")
        }
        try? fm.removeItem(atPath: userPath)
        do {
            try fm.createSymbolicLink(atPath: userPath, withDestinationPath: cli)
            return (true, "Installed at \(userPath) — make sure ~/.local/bin is on your PATH")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// Re-points `skydock` links that SkyDock made earlier but whose target is gone (the app was
    /// moved or renamed), so shell setup and hooks keep working. Only our
    /// own links, and only where no administrator password is needed.
    static func repairStaleLinks() {
        guard let cli = AppPaths.bundledCLI?.path else { return }
        let fm = FileManager.default
        for path in [systemPath, "/opt/homebrew/bin/skydock", userPath] {
            guard let destination = try? fm.destinationOfSymbolicLink(atPath: path),
                  destination.hasSuffix("Contents/Helpers/skydock"), destination != cli,
                  !fm.fileExists(atPath: destination),
                  fm.isWritableFile(atPath: (path as NSString).deletingLastPathComponent) else { continue }
            try? fm.removeItem(atPath: path)
            if (try? fm.createSymbolicLink(atPath: path, withDestinationPath: cli)) != nil {
                Log.app.info("Re-pointed \(path, privacy: .public) at this copy of SkyDock")
            }
        }
    }

    static func uninstall() {
        for path in [systemPath, userPath] {
            if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: path), dest.hasSuffix("Helpers/skydock") {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
    }
}
