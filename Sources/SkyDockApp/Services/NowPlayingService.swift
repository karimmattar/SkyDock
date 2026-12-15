import AppKit
import Combine
import SwiftUI
import SkyDockKit

struct NowPlayingInfo: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    /// Elapsed time as of `timestamp`.
    var elapsed: TimeInterval
    var timestamp: Date
    var rate: Double
    var isPlaying: Bool
    var bundleID: String?
    var artwork: NSImage?
    var artworkID: String?

    func position(at now: Date = Date()) -> TimeInterval {
        guard isPlaying else { return min(elapsed, duration > 0 ? duration : elapsed) }
        let value = elapsed + now.timeIntervalSince(timestamp) * (rate > 0 ? rate : 1)
        return duration > 0 ? min(max(0, value), duration) : max(0, value)
    }

    var hasTimeline: Bool { duration > 1 }
}

/// Now Playing for every app (Music, Spotify, browsers, podcasts…).
///
/// Primary source: the MediaRemote bridge hosted by /usr/bin/perl (works on macOS 13–26).
/// Fallback: Music/Spotify distributed notifications + AppleScript controls.
final class NowPlayingService: ObservableObject {
    enum Source: String { case none, bridge, appNotifications }

    @Published private(set) var info: NowPlayingInfo?
    /// The playing track's color: its artwork's, or Home's red without artwork.
    @Published private(set) var tint: Color = DockTab.home.tint
    @Published private(set) var source: Source = .none

    private let activities: ActivityCenter
    private let settings: SettingsStore
    private let bridge = MediaBridgeProcess()
    private var restartAttempts = 0
    /// Between `start()` and `stop()`. Nothing runs while Home and Now Playing are both off.
    private var isRunning = false

    /// Whether anything shows what's playing: the Home tab or the Now Playing live activity.
    static func isWanted(_ prefs: Preferences) -> Bool {
        !prefs.hiddenTabs.contains(.home) || prefs.isActivityEnabled(.media)
    }
    private var fallbackObservers: [NSObjectProtocol] = []
    private var pausedSince: Date?
    private var pauseHideWorkItem: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()

    static let activityID = "media"

    init(activities: ActivityCenter, settings: SettingsStore) {
        self.activities = activities
        self.settings = settings
        settings.$prefs.map(\.showMediaWhenPaused).removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateActivity() } }
            .store(in: &cancellables)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        restartAttempts = 0
        bridge.onMessage = { [weak self] message in
            // Messages already on their way when it stopped are dropped.
            guard let self, self.isRunning else { return }
            self.handleBridge(message)
        }
        bridge.onExit = { [weak self] status in self?.bridgeExited(status: status) }
        if bridge.start() {
            source = .bridge
            Log.media.info("Media bridge started")
        } else {
            startFallback()
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        bridge.stop()
        fallbackObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        fallbackObservers.removeAll()
        source = .none
        apply(nil)
    }

    // MARK: Controls

    enum Command: Int {
        case play = 0, pause = 1, togglePlayPause = 2, stop = 3, next = 4, previous = 5
    }

    func send(_ command: Command) {
        // Optimistic UI so the button responds instantly.
        if var current = info, command == .togglePlayPause || command == .play || command == .pause {
            let now = Date()
            current.elapsed = current.position(at: now)
            current.timestamp = now
            current.isPlaying = command == .play ? true : (command == .pause ? false : !current.isPlaying)
            info = current
            updateActivity()
        }
        if source == .bridge, bridge.isRunning {
            bridge.send("cmd \(command.rawValue)")
            return
        }
        appleScriptControl(command)
    }

    func seek(to seconds: TimeInterval) {
        guard var current = info else { return }
        current.elapsed = seconds
        current.timestamp = Date()
        info = current
        if source == .bridge, bridge.isRunning {
            bridge.send("seek \(seconds)")
        } else if let bundle = current.bundleID, bundle == "com.spotify.client" || bundle == "com.apple.Music" {
            runAppleScript("tell application id \"\(bundle)\" to set player position to \(Int(seconds))")
        }
    }

    func openPlayerApp() {
        guard let bundle = info?.bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Bridge

    private func handleBridge(_ message: [String: Any]) {
        restartAttempts = 0
        guard let type = message["type"] as? String else { return }
        if type == "empty" {
            apply(nil)
            return
        }
        guard type == "info" else { return }
        let title = (message["title"] as? String) ?? ""
        guard !title.isEmpty else { apply(nil); return }

        var artwork = info?.artwork
        let artworkID = message["artworkId"] as? String
        if let base64 = message["artwork"] as? String, let data = Data(base64Encoded: base64), let image = NSImage(data: data) {
            artwork = image
        } else if artworkID == nil || artworkID != info?.artworkID {
            artwork = artworkID == nil ? nil : artwork
        }
        let timestamp = (message["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
        let rate = (message["rate"] as? Double) ?? 0
        let playing = (message["playing"] as? Bool) ?? (rate > 0)
        let next = NowPlayingInfo(
            title: title,
            artist: (message["artist"] as? String) ?? "",
            album: (message["album"] as? String) ?? "",
            duration: (message["duration"] as? Double) ?? 0,
            elapsed: (message["elapsed"] as? Double) ?? 0,
            timestamp: timestamp,
            rate: rate,
            isPlaying: playing,
            bundleID: message["bundle"] as? String,
            artwork: artwork,
            artworkID: artworkID
        )
        apply(next)
    }

    private func bridgeExited(status: Int32) {
        guard isRunning else { return }
        Log.media.error("Media bridge exited with status \(status)")
        guard restartAttempts < 3 else {
            startFallback()
            return
        }
        restartAttempts += 1
        let delay = Double(restartAttempts * restartAttempts) * 2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            // Not if it was stopped in the meantime.
            guard let self, self.isRunning, self.source == .bridge else { return }
            if !self.bridge.start() { self.startFallback() }
        }
    }

    // MARK: Fallback (Music & Spotify)

    private func startFallback() {
        guard source != .appNotifications else { return }
        source = .appNotifications
        Log.media.info("Using Music/Spotify notifications for Now Playing")
        let center = DistributedNotificationCenter.default()
        let names = ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo", "com.spotify.client.PlaybackStateChanged"]
        for name in names {
            let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                self?.handleAppNotification(note)
            }
            fallbackObservers.append(token)
        }
    }

    private func handleAppNotification(_ note: Notification) {
        guard let user = note.userInfo else { return }
        let isSpotify = note.name.rawValue.contains("spotify")
        let state = (user["Player State"] as? String) ?? ""
        if state == "Stopped" { apply(nil); return }
        let title = (user["Name"] as? String) ?? ""
        guard !title.isEmpty else { return }
        let durationMS = (user["Duration"] as? Double) ?? (user["Total Time"] as? Double) ?? 0
        let position = (user["Playback Position"] as? Double) ?? 0
        let bundle = isSpotify ? "com.spotify.client" : "com.apple.Music"
        let sameTrack = info?.title == title && info?.bundleID == bundle
        var next = NowPlayingInfo(
            title: title,
            artist: (user["Artist"] as? String) ?? "",
            album: (user["Album"] as? String) ?? "",
            duration: durationMS / 1000,
            elapsed: position,
            timestamp: Date(),
            rate: state == "Playing" ? 1 : 0,
            isPlaying: state == "Playing",
            bundleID: bundle,
            artwork: sameTrack ? info?.artwork : nil,
            artworkID: nil
        )
        if !sameTrack, isSpotify {
            fetchSpotifyArtwork { [weak self] image in
                guard let self, var current = self.info, current.title == title else { return }
                current.artwork = image
                self.apply(current)
            }
        }
        if sameTrack, !isSpotify, let current = info, !next.isPlaying {
            next.elapsed = current.position()
        }
        apply(next)
    }

    private func fetchSpotifyArtwork(_ completion: @escaping (NSImage?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let script = NSAppleScript(source: "tell application id \"com.spotify.client\" to get artwork url of current track")
            var error: NSDictionary?
            let urlString = script?.executeAndReturnError(&error).stringValue
            guard let urlString, let url = URL(string: urlString), url.scheme == "https" else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            URLSession.shared.dataTask(with: url) { data, _, _ in
                let image = data.flatMap { NSImage(data: $0) }
                DispatchQueue.main.async { completion(image) }
            }.resume()
        }
    }

    private func appleScriptControl(_ command: Command) {
        let bundle = info?.bundleID ?? "com.apple.Music"
        guard bundle == "com.spotify.client" || bundle == "com.apple.Music" else {
            MediaKeys.post(command)
            return
        }
        let verb: String
        switch command {
        case .play: verb = "play"
        case .pause: verb = "pause"
        case .togglePlayPause: verb = "playpause"
        case .stop: verb = "pause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        }
        runAppleScript("tell application id \"\(bundle)\" to \(verb)")
    }

    private func runAppleScript(_ source: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error { Log.media.error("AppleScript failed: \(String(describing: error))") }
        }
    }

    // MARK: State → UI

    private func apply(_ next: NowPlayingInfo?) {
        let artworkChanged = next?.artwork !== info?.artwork
        info = next
        if artworkChanged {
            if let color = next?.artwork?.averageColor {
                tint = Color(nsColor: color)
            } else {
                tint = DockTab.home.tint
            }
        }
        updateActivity()
    }

    private func updateActivity() {
        pauseHideWorkItem?.cancel()
        guard let info else {
            activities.remove(id: Self.activityID)
            return
        }
        let activity = LiveActivity(
            id: Self.activityID,
            kind: .media,
            leading: .artwork(info.artwork, fallback: "music.note"),
            trailing: .audioBars(playing: info.isPlaying, tint),
            title: info.title,
            subtitle: info.artist,
            tab: .home
        )
        if info.isPlaying {
            activities.set(activity)
        } else if settings.prefs.showMediaWhenPaused {
            activities.set(activity)
        } else {
            // Keep it briefly so a quick pause/play doesn't flicker the island.
            activities.set(activity, lifetime: 4)
        }
    }
}

/// Owns the `/usr/bin/perl media-bridge.pl` child process.
final class MediaBridgeProcess {
    var onMessage: (([String: Any]) -> Void)?
    var onExit: ((Int32) -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var stopping = false

    var isRunning: Bool { process?.isRunning ?? false }

    static var resources: (perl: String, script: String, library: String)? {
        let perl = "/usr/bin/perl"
        guard FileManager.default.isExecutableFile(atPath: perl),
              let script = Bundle.main.path(forResource: "media-bridge", ofType: "pl") else { return nil }
        let library = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/libSkyDockMediaBridge.dylib").path
        guard FileManager.default.fileExists(atPath: library) else { return nil }
        return (perl, script, library)
    }

    @discardableResult
    func start() -> Bool {
        guard !isRunning, let resources = Self.resources else { return false }
        stopping = false
        let process = Process()
        process.executableURL = URL(fileURLWithPath: resources.perl)
        process.arguments = [resources.script, resources.library, "stream"]
        process.environment = Self.environment(from: ProcessInfo.processInfo.environment)

        let stdout = Pipe(), stdin = Pipe()
        process.standardOutput = stdout
        process.standardInput = stdin
        process.standardError = FileHandle.nullDevice
        // Each run gets its own line buffer: a restart never sees the old process's half line.
        // FileHandle calls one handle's readability handler one at a time.
        let lines = JSONLineBuffer()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let objects = lines.append(data)
            guard !objects.isEmpty else { return }
            DispatchQueue.main.async { objects.forEach { self?.onMessage?($0) } }
        }
        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self, !self.stopping else { return }
                self.process = nil
                self.onExit?(proc.terminationStatus)
            }
        }
        do {
            try process.run()
        } catch {
            Log.media.error("Could not launch media bridge: \(error.localizedDescription)")
            return false
        }
        self.process = process
        self.input = stdin.fileHandleForWriting
        self.output = stdout.fileHandleForReading
        return true
    }

    /// Only what Perl and the bridge need. Nothing else from SkyDock's environment reaches the
    /// interpreter: `PERL5LIB`, `PERLLIB`, `PERL5OPT`, `PERL5DB` and friends would change what it
    /// loads or runs.
    static func environment(from parent: [String: String]) -> [String: String] {
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        for key in ["HOME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "USER", "LOGNAME"] {
            if let value = parent[key], !value.isEmpty { environment[key] = value }
        }
        return environment
    }

    func send(_ line: String) {
        guard isRunning, let data = (line + "\n").data(using: .utf8) else { return }
        do {
            try input?.write(contentsOf: data)
        } catch {
            Log.media.error("Bridge write failed: \(error.localizedDescription)")
        }
    }

    func stop() {
        stopping = true
        output?.readabilityHandler = nil
        output = nil
        try? input?.close()
        input = nil
        process?.terminate()
        process = nil
    }
}

/// Splits a byte stream into JSON-object lines. One per bridge run; used by one reader at a time.
final class JSONLineBuffer: @unchecked Sendable {
    private var buffer = Data()
    static let limit = 16 * 1024 * 1024

    func append(_ data: Data) -> [[String: Any]] {
        buffer.append(data)
        var objects: [[String: Any]] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            objects.append(object)
        }
        if buffer.count > Self.limit { buffer.removeAll() }
        return objects
    }
}

/// Last-resort media control: synthesize hardware media keys (needs Accessibility).
enum MediaKeys {
    static func post(_ command: NowPlayingService.Command) {
        let key: Int32
        switch command {
        case .play, .pause, .togglePlayPause, .stop: key = 16 // NX_KEYTYPE_PLAY
        case .next: key = 17 // NX_KEYTYPE_NEXT
        case .previous: key = 18 // NX_KEYTYPE_PREVIOUS
        }
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = Int((key << 16) | (down ? 0xA00 : 0xB00))
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags,
                                           timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                           data1: data1, data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

// MARK: - Demo data (snapshot rendering only)

extension NowPlayingService {
    func loadDemo(artwork: NSImage?) {
        apply(NowPlayingInfo(title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming",
                             duration: 243, elapsed: 97, timestamp: Date(), rate: 1, isPlaying: true,
                             bundleID: "com.apple.Music", artwork: artwork, artworkID: "demo"))
    }
}
