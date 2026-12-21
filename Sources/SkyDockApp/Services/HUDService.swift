import AppKit
import CoreAudio
import SwiftUI
import SkyDockKit

/// Volume & brightness feedback in the notch.
///
/// * Observe mode (default, no permissions): listens to CoreAudio volume/mute changes and to
///   DisplayServices brightness changes, and shows a compact level indicator.
/// * Replace mode (opt-in, needs Accessibility): intercepts the hardware volume and
///   brightness keys, applies the change itself and suppresses the system OSD.
final class HUDService {
    private let activities: ActivityCenter
    private let settings: SettingsStore
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    /// The listeners on `deviceID`, kept so they can be removed when the output device changes
    /// (otherwise each switch back to a device would add another and fire twice).
    private var deviceListeners: [(address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var suppressUntil = Date.distantPast
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var lastVolume: Float?
    private var lastMuted: Bool?
    private var lastBrightness: Float?
    private var observingBrightness = false
    private var brightnessQuietUntil = Date.distantPast

    /// Smallest brightness change shown in observe mode. A key press moves 1/16, or 1/64 with
    /// ⌥⇧; automatic brightness drifts in smaller steps and isn't worth a HUD.
    static let minimumBrightnessChange: Float = 1.0 / 80

    static let activityID = "hud"

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
    }

    deinit {
        // The event tap and CoreAudio blocks hold this object unretained: remove them first.
        removeTap()
        detachFromDevice()
        if let block = defaultDeviceListener {
            var address = Self.defaultDeviceAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
        }
    }

    func start() {
        installDefaultDeviceListener()
        attachToDefaultDevice()
        // Don't flash the HUD for the values read at launch.
        suppressUntil = Date().addingTimeInterval(1.5)
        updateKeyInterception()
        observeBrightness()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            // The level can jump as displays wake; that isn't something the user just did.
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.brightnessQuietUntil = Date().addingTimeInterval(3)
            }
        }
        // A closed lid hides the built-in display; start watching once it's back.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.observeBrightness()
        }
    }

    // MARK: Brightness (observe mode)

    private func observeBrightness() {
        guard !observingBrightness else { return }
        lastBrightness = Brightness.get()
        observingBrightness = Brightness.observe { [weak self] level in self?.brightnessChanged(level) }
    }

    private func brightnessChanged(_ level: Float) {
        let previous = lastBrightness
        lastBrightness = level
        // With "Replace the system HUD" on, SkyDock set this level itself and already showed it.
        guard eventTap == nil, settings.prefs.showBrightnessHUD,
              Date() > suppressUntil, Date() > brightnessQuietUntil,
              let previous, abs(level - previous) >= Self.minimumBrightnessChange else { return }
        showBrightness(level)
    }

    func settingsChanged() { updateKeyInterception() }

    // MARK: CoreAudio

    private static var defaultDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private func installDefaultDeviceListener() {
        guard defaultDeviceListener == nil else { return }
        var address = Self.defaultDeviceAddress
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.attachToDefaultDevice() }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block) == noErr {
            defaultDeviceListener = block
        }
    }

    private func detachFromDevice() {
        for listener in deviceListeners {
            var address = listener.address
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, DispatchQueue.main, listener.block)
        }
        deviceListeners.removeAll()
    }

    private func attachToDefaultDevice() {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = Self.defaultDeviceAddress
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return }
        guard id != deviceID else { return }
        detachFromDevice()
        deviceID = id
        lastVolume = volume()
        lastMuted = isMuted()
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            var address = Self.address(selector)
            // Some devices expose volume per channel only (element 1).
            if !AudioObjectHasProperty(id, &address) { address.mElement = 1 }
            guard AudioObjectHasProperty(id, &address) else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self, id] _, _ in
                guard let self, id == self.deviceID else { return }
                self.volumeChanged()
            }
            if AudioObjectAddPropertyListenerBlock(id, &address, DispatchQueue.main, block) == noErr {
                deviceListeners.append((address, block))
            }
        }
    }

    func volume() -> Float? {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var address = Self.address(kAudioDevicePropertyVolumeScalar)
            address.mElement = element
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var value = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr { return value }
        }
        return nil
    }

    func isMuted() -> Bool {
        var address = Self.address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    @discardableResult
    func setVolume(_ newValue: Float) -> Bool {
        var value = min(max(newValue, 0), 1)
        var ok = false
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            var address = Self.address(kAudioDevicePropertyVolumeScalar)
            address.mElement = element
            var settable: DarwinBoolean = false
            guard AudioObjectHasProperty(deviceID, &address),
                  AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr, settable.boolValue else { continue }
            if AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr {
                ok = true
                if element == kAudioObjectPropertyElementMain { break }
            }
        }
        if value > 0, isMuted() { setMuted(false) }
        return ok
    }

    func volumeIsSettable() -> Bool {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var address = Self.address(kAudioDevicePropertyVolumeScalar)
            address.mElement = element
            var settable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &address),
               AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr, settable.boolValue { return true }
        }
        return false
    }

    func setMuted(_ muted: Bool) {
        var address = Self.address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(deviceID, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    private func volumeChanged() {
        let volume = self.volume() ?? 0
        let muted = isMuted()
        defer { lastVolume = volume; lastMuted = muted }
        guard Date() > suppressUntil, settings.prefs.showVolumeHUD else { return }
        // Ignore no-op notifications (some devices fire on unrelated changes).
        if let lastVolume, let lastMuted, abs(lastVolume - volume) < 0.001, lastMuted == muted { return }
        showVolume(volume, muted: muted)
    }

    func showVolume(_ volume: Float, muted: Bool) {
        let symbol: String
        if muted || volume < 0.001 { symbol = "speaker.slash.fill" }
        else if volume < 0.34 { symbol = "speaker.wave.1.fill" }
        else if volume < 0.67 { symbol = "speaker.wave.2.fill" }
        else { symbol = "speaker.wave.3.fill" }
        activities.set(LiveActivity(id: Self.activityID, kind: .hud, leading: .symbol(symbol, .white),
                                    trailing: .level(muted ? 0 : Double(volume), FeatureArea.levels.tint),
                                    title: "Volume", subtitle: muted ? "Muted" : Format.percent(Double(volume))),
                       lifetime: 1.6)
    }

    func showBrightness(_ value: Float) {
        guard settings.prefs.showBrightnessHUD else { return }
        let symbol = value < 0.5 ? "sun.min.fill" : "sun.max.fill"
        activities.set(LiveActivity(id: Self.activityID, kind: .hud, leading: .symbol(symbol, .white),
                                    trailing: .level(Double(value), FeatureArea.levels.tint), title: "Brightness",
                                    subtitle: Format.percent(Double(value))), lifetime: 1.6)
    }

    // MARK: Key interception (opt-in)

    private func updateKeyInterception() {
        let wanted = settings.prefs.replaceSystemHUD && AXIsProcessTrusted()
        if wanted && eventTap == nil { installTap() }
        if !wanted && eventTap != nil { removeTap() }
    }

    private func installTap() {
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<HUDService>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = service.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return service.handleSystemEvent(event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: context) else {
            Log.services.error("Could not create event tap for HUD keys")
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        tapSource = source
    }

    private func removeTap() {
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        // Invalidate it: the tap's callback holds this object unretained.
        if let tap = eventTap { CFMachPortInvalidate(tap) }
        eventTap = nil
        tapSource = nil
    }

    /// Returns true when the event was handled and must be swallowed.
    private func handleSystemEvent(_ cgEvent: CGEvent) -> Bool {
        guard let event = NSEvent(cgEvent: cgEvent), event.type == .systemDefined, event.subtype.rawValue == 8 else { return false }
        let keyCode = Int32((event.data1 & 0xFFFF_0000) >> 16)
        let keyFlags = event.data1 & 0x0000_FFFF
        let isDown = ((keyFlags & 0xFF00) >> 8) == 0xA
        let fine = event.modifierFlags.contains(.option) && event.modifierFlags.contains(.shift)
        let step: Float = fine ? 1.0 / 64.0 : 1.0 / 16.0
        switch keyCode {
        case 0, 1: // NX_KEYTYPE_SOUND_UP / DOWN
            // Decide the same way for key down and key up: devices whose volume we can't set
            // (some HDMI/USB outputs) keep the system's own handling for the whole key press.
            guard settings.prefs.showVolumeHUD, volumeIsSettable() else { return false }
            if isDown {
                let current = volume() ?? 0
                let target = keyCode == 0 ? current + step : current - step
                guard setVolume((target / step).rounded() * step) else { return false }
                suppressUntil = Date().addingTimeInterval(0.3)
                showVolume(volume() ?? target, muted: isMuted())
            }
            return true
        case 7: // NX_KEYTYPE_MUTE
            var muteAddress = Self.address(kAudioDevicePropertyMute)
            guard settings.prefs.showVolumeHUD, AudioObjectHasProperty(deviceID, &muteAddress) else { return false }
            if isDown {
                setMuted(!isMuted())
                suppressUntil = Date().addingTimeInterval(0.3)
                showVolume(volume() ?? 0, muted: isMuted())
            }
            return true
        case 2, 3: // NX_KEYTYPE_BRIGHTNESS_UP / DOWN
            guard settings.prefs.showBrightnessHUD, let current = Brightness.get() else { return false }
            if isDown {
                let target = keyCode == 2 ? current + step : current - step
                guard Brightness.set(min(max((target / step).rounded() * step, 0), 1)) else { return false }
                showBrightness(Brightness.get() ?? target)
            }
            return true
        default:
            return false
        }
    }
}

/// Built-in display brightness through the DisplayServices private framework, resolved at
/// runtime. Returns nil/false when unavailable so callers fall back to the system.
enum Brightness {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter: GetFn? = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: GetFn.self) }
    private static let setter: SetFn? = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetFn.self) }

    private typealias RegisterFn = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback) -> Int32
    private static let register: RegisterFn? = handle.flatMap { dlsym($0, "DisplayServicesRegisterForBrightnessChangeNotifications") }
        .map { unsafeBitCast($0, to: RegisterFn.self) }
    private static var changeHandler: ((Float) -> Void)?

    private static var builtInDisplay: CGDirectDisplayID? {
        NSScreen.screens.first(where: { $0.isBuiltIn })?.displayID
    }

    static func get() -> Float? {
        guard let getter, let display = builtInDisplay else { return nil }
        var value: Float = 0
        return getter(display, &value) == 0 ? value : nil
    }

    static func set(_ value: Float) -> Bool {
        guard let setter, let display = builtInDisplay else { return false }
        return setter(display, value) == 0
    }

    /// Calls `handler` on the main queue with the new level each time the built-in display's
    /// brightness is set: by the keys, Control Center, System Settings or automatic brightness.
    /// Needs no permission. Returns false when there's no built-in display or no API.
    static func observe(_ handler: @escaping (Float) -> Void) -> Bool {
        guard let register, let display = builtInDisplay else { return false }
        changeHandler = handler
        let callback: CFNotificationCallback = { _, _, _, _, info in
            guard let level = ((info as NSDictionary?)?["value"] as? NSNumber)?.floatValue else { return }
            if Thread.isMainThread { Brightness.changeHandler?(level) }
            else { DispatchQueue.main.async { Brightness.changeHandler?(level) } }
        }
        return register(display, nil, callback) == 0
    }
}
