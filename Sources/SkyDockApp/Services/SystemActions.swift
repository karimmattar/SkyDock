import AppKit
import CoreAudio
import SwiftUI
import SkyDockKit
import Vision

/// One-shot system actions for the Command Bar and the Actions tab: screen tools (color picker,
/// text and QR codes from the screen), audio devices, and system toggles. Each reports its
/// result in the island. Nothing here runs in the background.
final class SystemActions {
    private let activities: ActivityCenter
    private let settings: SettingsStore
    private let permissions: PermissionsCenter
    /// Keeps the color sampler alive while it is open.
    private var sampler: NSColorSampler?

    init(activities: ActivityCenter, settings: SettingsStore, permissions: PermissionsCenter) {
        self.activities = activities
        self.settings = settings
        self.permissions = permissions
    }

    private func announce(_ title: String, body: String? = nil, symbol: String, style: NotifyStyle = .info,
                          action: BannerAction? = nil, actionTitle: String? = nil, duration: TimeInterval = 3) {
        let color: Color = style == .error ? .failure : (style == .warning ? .warning : (style == .success ? .success : DockTab.actions.tint))
        activities.post(Banner(key: "system-action", leading: .symbol(symbol, color), title: title, body: body,
                               style: style, duration: duration, actionTitle: actionTitle, action: action))
    }

    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: Screen tools

    /// The system color sampler (magnifier); copies the picked color as hex.
    func pickColor() {
        let sampler = NSColorSampler()
        self.sampler = sampler
        sampler.show { [weak self] color in
            guard let self else { return }
            self.sampler = nil
            guard let rgb = color?.usingColorSpace(.sRGB) else { return }
            let hex = String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                             Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
            self.copy(hex)
            self.activities.post(Banner(key: "system-action", leading: .symbol("circle.fill", Color(nsColor: rgb)),
                                        title: "Copied \(hex)",
                                        body: String(format: "rgb(%d, %d, %d)", Int((rgb.redComponent * 255).rounded()),
                                                     Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded())),
                                        style: .info, duration: 3))
        }
    }

    enum ScreenReading { case text, qrCode }

    /// Lets the person select part of the screen, then copies the text (or QR code) in it.
    /// Recognition runs on this Mac (Vision); the screenshot is deleted right after.
    func readFromScreen(_ mode: ScreenReading) {
        guard ensureScreenRecording() else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("skydock-capture-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", file.path]   // interactive selection, no sound
        process.terminationHandler = { [weak self] _ in
            defer { try? FileManager.default.removeItem(at: file) }
            guard let image = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let result = mode == .text ? Self.recognizeText(in: image) : Self.detectCode(in: image)
            DispatchQueue.main.async { self?.finishReading(mode, result: result) }
        }
        do { try process.run() } catch {
            announce("Couldn't start a screen selection", body: error.localizedDescription, symbol: "exclamationmark.triangle.fill", style: .error)
        }
    }

    private func finishReading(_ mode: ScreenReading, result: String?) {
        guard let result, !result.isEmpty else {
            announce(mode == .text ? "No text found" : "No QR code found", body: "Try selecting a larger area.",
                     symbol: mode == .text ? "text.viewfinder" : "qrcode.viewfinder", style: .warning)
            return
        }
        copy(result)
        switch mode {
        case .text:
            let lines = result.components(separatedBy: .newlines).count
            announce("Copied text", body: lines > 1 ? "\(lines) lines" : AgentHookParser.summarize(result, limit: 60),
                     symbol: "text.viewfinder", style: .success)
        case .qrCode:
            let url = URL(string: result).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
            announce("Copied QR code", body: AgentHookParser.summarize(result, limit: 60), symbol: "qrcode.viewfinder",
                     style: .success, action: url.map { .openURL($0) }, actionTitle: url == nil ? nil : "Open", duration: 6)
        }
    }

    static func recognizeText(in image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func detectCode(in image: CGImage) -> String? {
        let request = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.compactMap(\.payloadStringValue).first
    }

    /// Screen Recording is needed to see other apps' windows in a screenshot. Asks once;
    /// afterwards points to System Settings.
    private func ensureScreenRecording() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !CGRequestScreenCaptureAccess() {
            announce("Allow Screen Recording", body: "SkyDock needs it to read text and QR codes from the screen.",
                     symbol: "rectangle.dashed.badge.record", style: .warning,
                     action: PermissionKind.screenRecording.settingsURL.map { .openURL($0) }, actionTitle: "Open Settings", duration: 8)
        }
        permissions.refresh()
        return CGPreflightScreenCaptureAccess()
    }

    // MARK: System

    /// Locks the screen like ⌃⌘Q. Uses the login framework's lock call, which macOS's own
    /// menu uses; falls back to sleeping the displays (which locks if a password is required).
    func lockScreen() {
        typealias LockFunction = @convention(c) () -> Void
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let symbol = dlsym(handle, "SACLockScreenImmediate") {
            unsafeBitCast(symbol, to: LockFunction.self)()
            return
        }
        sleepDisplays()
    }

    func sleepDisplays() {
        run("/usr/bin/pmset", ["displaysleepnow"])
    }

    func toggleDarkMode() {
        runAppleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode",
                       failure: "Couldn't switch the appearance")
    }

    func emptyTrash() {
        runAppleScript("tell application \"Finder\" to empty trash", failure: "Couldn't empty the Trash") { [weak self] in
            self?.announce("Trash emptied", symbol: "trash.fill", style: .success)
        }
    }

    /// Ejects every removable or ejectable volume (disk images, USB drives, SD cards).
    func ejectAll() {
        let keys: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey, .volumeLocalizedNameKey]
        let volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [])
            .filter { url in
                guard url.path != "/", let values = try? url.resourceValues(forKeys: Set(keys)) else { return false }
                return values.volumeIsEjectable == true || (values.volumeIsRemovable == true && values.volumeIsInternal != true)
            }
        guard !volumes.isEmpty else {
            announce("Nothing to eject", symbol: "eject", style: .info)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failed: [String] = []
            for volume in volumes {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: volume) } catch { failed.append(volume.lastPathComponent) }
            }
            DispatchQueue.main.async {
                if failed.isEmpty {
                    self?.announce("Ejected \(volumes.count) disk\(volumes.count == 1 ? "" : "s")", symbol: "eject.fill", style: .success)
                } else {
                    self?.announce("Couldn't eject " + failed.joined(separator: ", "), body: "It may be in use.",
                                   symbol: "eject", style: .warning)
                }
            }
        }
    }

    var desktopIconsHidden: Bool { !(Self.finderBool("CreateDesktop") ?? true) }
    var hiddenFilesShown: Bool { Self.finderBool("AppleShowAllFiles") ?? false }

    func toggleDesktopIcons() {
        let hide = !desktopIconsHidden
        setFinder("CreateDesktop", !hide)
        announce(hide ? "Desktop icons hidden" : "Desktop icons shown", symbol: "menubar.dock.rectangle", style: .success)
    }

    func toggleHiddenFiles() {
        let show = !hiddenFilesShown
        setFinder("AppleShowAllFiles", show)
        announce(show ? "Hidden files shown in Finder" : "Hidden files hidden in Finder", symbol: "eye", style: .success)
    }

    private static func finderBool(_ key: String) -> Bool? {
        let value = CFPreferencesCopyAppValue(key as CFString, "com.apple.finder" as CFString)
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String { return ["1", "true", "yes"].contains(text.lowercased()) }
        return nil
    }

    private func setFinder(_ key: String, _ value: Bool) {
        CFPreferencesSetAppValue(key as CFString, value as CFBoolean, "com.apple.finder" as CFString)
        CFPreferencesAppSynchronize("com.apple.finder" as CFString)
        run("/usr/bin/killall", ["Finder"])   // Finder relaunches by itself with the new setting
    }

    /// Asks every app with a Dock icon to quit (they can still ask to save). Finder and SkyDock
    /// stay; with `keepFrontmost`, so does the app in front.
    func quitApps(keepFrontmost: Bool) {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let keep: Set<String> = ["com.apple.finder", Bundle.main.bundleIdentifier ?? "app.skydock.SkyDock"]
        let targets = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !keep.contains($0.bundleIdentifier ?? "")
                && !(keepFrontmost && $0.processIdentifier == front) && $0.processIdentifier != getpid()
        }
        targets.forEach { $0.terminate() }
        announce(targets.isEmpty ? "No apps to quit" : "Asked \(targets.count) app\(targets.count == 1 ? "" : "s") to quit",
                 symbol: "xmark.app.fill", style: targets.isEmpty ? .info : .success)
    }

    // MARK: Audio

    struct AudioDevice: Identifiable, Equatable {
        let id: AudioObjectID
        let name: String
    }

    static func outputDevices() -> [AudioDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  let name = deviceName(id) else { return nil }
            return AudioDevice(id: id, name: name)
        }
    }

    static func deviceName(_ id: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr, let value = name?.takeRetainedValue() else { return nil }
        return value as String
    }

    static func defaultDevice(input: Bool) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// Makes `device` the output for music, calls and system sounds.
    func setOutput(_ device: AudioDevice) {
        var id = device.id
        var ok = true
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            ok = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                            UInt32(MemoryLayout<AudioObjectID>.size), &id) == noErr && ok
        }
        announce(ok ? "Sound output: \(device.name)" : "Couldn't switch to \(device.name)", symbol: "hifispeaker.fill",
                 style: ok ? .success : .error)
    }

    /// Whether the default microphone is muted (or its input level is zero).
    static func isMicrophoneMuted() -> Bool {
        guard let id = defaultDevice(input: true) else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(id, &address), AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr {
            return value != 0
        }
        return false
    }

    /// Mutes or unmutes the default microphone with its own mute switch. Reports when the
    /// device has none, rather than claiming success.
    func toggleMicrophone() {
        guard let id = Self.defaultDevice(input: true) else {
            announce("No microphone found", symbol: "mic.slash", style: .warning)
            return
        }
        let mute = !Self.isMicrophoneMuted()
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var settable: DarwinBoolean = false
        var value: UInt32 = mute ? 1 : 0
        guard AudioObjectHasProperty(id, &address), AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue,
              AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr else {
            announce("This microphone can't be muted here", body: Self.deviceName(id), symbol: "mic", style: .warning)
            return
        }
        announce(mute ? "Microphone muted" : "Microphone on", body: Self.deviceName(id),
                 symbol: mute ? "mic.slash.fill" : "mic.fill", style: mute ? .warning : .success)
    }

    // MARK: Helpers

    private func run(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// Runs a fixed AppleScript off the main thread. macOS asks once for permission to control
    /// the target app (Automation).
    private func runAppleScript(_ source: String, failure: String, success: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            DispatchQueue.main.async {
                if let error {
                    let message = error[NSAppleScript.errorMessage] as? String
                    self?.announce(failure, body: message ?? "Allow SkyDock under Privacy & Security → Automation.",
                                   symbol: "exclamationmark.triangle.fill", style: .error,
                                   action: PermissionKind.automation.settingsURL.map { .openURL($0) }, actionTitle: "Settings", duration: 6)
                } else {
                    success?()
                }
            }
        }
    }
}
