import AppKit
import Security
import SwiftUI
import os.log
import SkyDockKit

/// Unified logging (view in Console.app with subsystem `app.skydock.SkyDock`).
enum Log {
    static let subsystem = SkyDockInfo.bundleIdentifier
    static let app = Logger(subsystem: subsystem, category: "app")
    static let notch = Logger(subsystem: subsystem, category: "notch")
    static let media = Logger(subsystem: subsystem, category: "media")
    static let ipc = Logger(subsystem: subsystem, category: "ipc")
    static let services = Logger(subsystem: subsystem, category: "services")
}

// MARK: - Agents

extension AgentKind {
    /// The agent's brand color, for its progress, limits and symbol.
    var tint: Color {
        switch self {
        case .claude: return .claude
        case .codex: return Color(hex: 0x6E8BF5)  // the blue-violet of the Codex app's icon
        case .gemini: return Color(hex: 0x4796E3) // Gemini blue
        case .antigravity: return Color(hex: 0x3C8CF0)
        case .cursor: return Color(.sRGB, red: 0.85, green: 0.85, blue: 0.9, opacity: 1)
        case .aider: return Color(.sRGB, red: 0.40, green: 0.85, blue: 0.55, opacity: 1)
        case .opencode: return Color(.sRGB, red: 0.95, green: 0.70, blue: 0.30, opacity: 1)
        case .copilot: return Color(.sRGB, red: 0.75, green: 0.55, blue: 1.0, opacity: 1)
        case .windsurf: return Color(hex: 0x3DD6B5)
        case .qwen: return Color(hex: 0x7A6CF0)
        case .droid: return Color(hex: 0xF27B35)
        case .generic: return .white
        }
    }

    var symbol: String {
        switch self {
        case .claude: return "sparkle"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .gemini: return "sparkles"
        case .antigravity: return "arrow.up.circle"
        case .cursor: return "cursorarrow.rays"
        case .aider: return "hammer"
        case .opencode: return "curlybraces"
        case .copilot: return "airplane"
        case .windsurf: return "wind"
        case .qwen: return "q.circle"
        case .droid: return "gearshape.2"
        case .generic: return "cpu"
        }
    }

    /// How the symbol is painted: Gemini's runs blue to purple to rose, like its sparkle;
    /// the others are their brand color.
    var symbolStyle: AnyShapeStyle {
        guard self == .gemini else { return AnyShapeStyle(tint) }
        return AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x4796E3), Color(hex: 0x9177C7), Color(hex: 0xCA6673)],
                                            startPoint: .bottomLeading, endPoint: .topTrailing))
    }

    /// Mac apps from the agent's maker. When one is installed, SkyDock shows its icon, read from
    /// macOS the way Finder and the Dock do, so the agent appears with its real logo without
    /// SkyDock shipping anyone's artwork.
    var appBundleIdentifiers: [String] {
        switch self {
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .codex: return ["com.openai.codex", "com.openai.chat"]
        case .gemini: return ["com.google.GeminiMacOS"]
        case .antigravity: return ["com.google.antigravity", "com.google.antigravity-ide"]
        case .cursor: return ["com.todesktop.230313mzl4w4u92"]
        case .windsurf: return ["com.exafunction.windsurf"]
        case .aider, .opencode, .copilot, .qwen, .droid, .generic: return []
        }
    }

    /// The icon of the agent's installed app, if there is one.
    var appIcon: NSImage? { AgentAppIcons.icon(for: self) }
}

/// Looks up each agent's app icon once per launch: asking Launch Services on every redraw
/// would be wasted work, and a newly installed app shows up the next time SkyDock starts.
/// Used from views, on the main thread.
enum AgentAppIcons {
    /// Off for docs renders, so screenshots are the same on every Mac and never show other
    /// companies' logos.
    static var isEnabled = true
    private static var cache: [AgentKind: NSImage?] = [:]

    static func icon(for kind: AgentKind) -> NSImage? {
        guard isEnabled else { return nil }
        if let cached = cache[kind] { return cached }
        let icon = kind.appBundleIdentifiers.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[kind] = .some(icon)
        return icon
    }
}

/// An agent's icon: its app's real icon when that app is installed, otherwise its symbol in
/// its brand color. `size` is the square it fills; app icons are drawn a little larger,
/// because macOS icons leave a margin around the artwork.
struct AgentIcon: View {
    let kind: AgentKind
    var size: CGFloat = 20

    var body: some View {
        if let icon = kind.appIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size * 1.2, height: size * 1.2)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: kind.symbol)
                .font(.system(size: size * 0.72, weight: .bold))
                .foregroundStyle(kind.symbolStyle)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Screens

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var isBuiltIn: Bool { CGDisplayIsBuiltin(displayID) != 0 }

    /// True for displays with a camera housing cutout (MacBook Pro/Air 2021+).
    var hasHardwareNotch: Bool {
        safeAreaInsets.top > 0 && auxiliaryTopLeftArea != nil && auxiliaryTopRightArea != nil
    }

    var menuBarHeight: CGFloat {
        let h = frame.maxY - visibleFrame.maxY
        return h > 0 ? h : NSStatusBar.system.thickness
    }

    var notchGeometry: NotchGeometry {
        NotchGeometry.make(
            screenFrame: frame,
            safeAreaTop: safeAreaInsets.top,
            auxiliaryLeftWidth: auxiliaryTopLeftArea?.width,
            auxiliaryRightWidth: auxiliaryTopRightArea?.width,
            menuBarHeight: menuBarHeight
        )
    }

    static func screen(withID id: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.displayID == id }
    }
}

extension NSWindow {
    /// Sizes the window's content and centers it on the screen the pointer is on (falling back
    /// to the main screen), keeping it inside the visible area on small displays. Call after
    /// `contentViewController` is set: hosting controllers resize the window when attached,
    /// so `center()` called earlier positions a differently sized frame.
    func place(contentSize: NSSize) {
        let mouse = NSEvent.mouseLocation
        let target = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? self.screen
        setContentSize(contentSize)
        guard let visible = target?.visibleFrame else { center(); return }
        var frame = self.frame
        frame.size.width = min(frame.width, visible.width)
        frame.size.height = min(frame.height, visible.height)
        frame.origin.x = visible.midX - frame.width / 2
        // Slightly above center, like system windows.
        frame.origin.y = min(visible.maxY - frame.height, visible.midY - frame.height / 2 + visible.height * 0.08)
        frame.origin.y = max(frame.origin.y, visible.minY)
        setFrame(frame, display: true)
    }
}

// MARK: - Files & processes

enum AppPaths {
    /// Used instead of `~/Library/Application Support/SkyDock` by runs that must never read or
    /// write the person's data (snapshot renders). Only takes effect if set before anything
    /// reads `supportDirectory`.
    static var rootOverride: URL?

    /// `~/Library/Application Support/SkyDock`, created once (0700) on first use.
    static let supportDirectory: URL = {
        let url = rootOverride ?? URL(fileURLWithPath: IPC.supportDirectory())
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // Clipboard history and the IPC socket live here. The folder may already exist with
        // looser permissions (made by hand, or restored from a backup), so tighten it on launch.
        if let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int,
           mode & 0o077 != 0 {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        return url
    }()

    static func file(_ name: String) -> URL { supportDirectory.appendingPathComponent(name) }

    /// Atomically writes app data readable only by the current user (0600). Recreates the
    /// folder if something removed it while the app runs.
    static func writePrivately(_ data: Data, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// The bundled `skydock` CLI.
    static var bundledCLI: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/skydock")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Preferred CLI path for hooks: an installed symlink if present (survives app moves), else the bundle copy.
    static var preferredCLIPath: String? {
        for candidate in ["/usr/local/bin/skydock", "/opt/homebrew/bin/skydock", NSHomeDirectory() + "/.local/bin/skydock"] {
            if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate),
               dest.hasSuffix("Contents/Helpers/skydock"), FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return bundledCLI?.path
    }
}

/// Runs a command and returns its output. Used for short, bounded tool invocations
/// (lsof, git, shortcuts…). Never call on the main thread for slow commands.
enum Shell {
    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
        var succeeded: Bool { status == 0 }
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 10,
                    environment: [String: String]? = nil, currentDirectory: String? = nil) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory) }
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        do {
            try process.run()
        } catch {
            out.fileHandleForWriting.closeFile()
            err.fileHandleForWriting.closeFile()
            group.wait()
            return Result(status: 127, stdout: "", stderr: error.localizedDescription)
        }
        // Foundation starts each child in its own process group, so signalling the group also
        // reaches what the command started (a login shell's children, a pipeline). Terminating
        // only the child left those running, holding the output pipes open, and the call hung.
        let pid = process.processIdentifier
        let timedOut = Flag()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
            guard process.isRunning else { return }
            timedOut.set()
            killpg(pid, SIGTERM)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { killpg(pid, SIGKILL) }
        }
        process.waitUntilExit()
        // Output ends when everything holding the pipes has exited. Something the command left
        // running in the background (`server &`) can hold them for good: stop waiting for it.
        if group.wait(timeout: .now() + (timedOut.isSet ? 3 : 2)) == .timedOut {
            return Result(status: timedOut.isSet ? 124 : process.terminationStatus, stdout: "",
                          stderr: timedOut.isSet ? "Timed out after \(Int(timeout)) s" : "Still running in the background")
        }
        return Result(status: timedOut.isSet ? 124 : process.terminationStatus,
                      stdout: String(decoding: outData, as: UTF8.self),
                      stderr: timedOut.isSet ? "Timed out after \(Int(timeout)) s" : String(decoding: errData, as: UTF8.self))
    }

    /// A flag set on one thread and read on another.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// Runs a command line through the user's login shell so PATH (Homebrew, nvm…) matches Terminal.
    static func runInLoginShell(_ command: String, timeout: TimeInterval = 120, currentDirectory: String? = nil) -> Result {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        return run(shell, ["-l", "-c", command], timeout: timeout, currentDirectory: currentDirectory ?? NSHomeDirectory())
    }
}

// MARK: - Code signature

/// The running app's code signature, as macOS saves privacy permissions against it.
enum CodeSignature {
    /// The designated requirement, as text. For an app signed with a certificate it names the
    /// app and the certificate, and stays the same across updates. For an ad hoc signature it's
    /// the code's own hash (`cdhash H"…"`), which changes with every build. Nil when unsigned.
    static func designatedRequirement() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess,
              let requirement else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }
}

// MARK: - Sounds & haptics

enum Feedback {
    static func haptic(_ enabled: Bool) {
        guard enabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    static func sound(_ name: String, enabled: Bool) {
        guard enabled else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }
}

// MARK: - Images

extension NSImage {
    /// Average color, used to tint media UI from album art. Draws the image once into an 8 × 8
    /// bitmap (no TIFF round trip), so it's cheap even for large artwork.
    var averageColor: NSColor? {
        var rect = NSRect(origin: .zero, size: size)
        guard let cgImage = cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[i + 3]) / 255
            guard alpha > 0.05 else { continue }
            // Premultiplied: divide by alpha to get the real color.
            r += Double(pixels[i]) / 255 / alpha
            g += Double(pixels[i + 1]) / 255 / alpha
            b += Double(pixels[i + 2]) / 255 / alpha
            n += 1
        }
        guard n > 0 else { return nil }
        var color = NSColor(deviceRed: r / n, green: g / n, blue: b / n, alpha: 1)
        // Keep it vivid and readable on black.
        if let hsb = color.usingColorSpace(.deviceRGB) {
            let brightness = max(hsb.brightnessComponent, 0.75)
            let saturation = min(max(hsb.saturationComponent, 0.35), 0.9)
            color = NSColor(hue: hsb.hueComponent, saturation: saturation, brightness: brightness, alpha: 1)
        }
        return color
    }
}

extension NSWorkspace {
    func appIcon(bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let cached = AppLookupCache.icons.object(forKey: bundleID as NSString) { return cached }
        guard let url = urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = icon(forFile: url.path)
        AppLookupCache.icons.setObject(image, forKey: bundleID as NSString)
        return image
    }

    func appName(bundleID: String?) -> String? {
        guard let bundleID else { return nil }
        if let cached = AppLookupCache.names.object(forKey: bundleID as NSString) { return cached as String }
        guard let url = urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        AppLookupCache.names.setObject(name as NSString, forKey: bundleID as NSString)
        return name
    }
}

/// Finding an app by bundle ID asks Launch Services and reads the disk, and views do it in
/// `body` on every redraw (clipboard rows, the shelf, Now Playing). Found apps are
/// remembered; an app that isn't found is looked up again next time, in case it was just
/// installed. NSCache is thread-safe and gives memory back under pressure.
private enum AppLookupCache {
    static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()
    static let names: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 500
        return cache
    }()
}

/// Bundle identifiers of terminal-like apps (used to suppress redundant notifications).
enum TerminalApps {
    static let bundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.jetbrains.intellij", "co.zeit.hyper",
        "com.raphaelamorim.rio", "app.tabby", "com.exafunction.windsurf",
    ]

    static let termProgramToBundle: [String: String] = [
        "Apple_Terminal": "com.apple.Terminal", "iTerm.app": "com.googlecode.iterm2", "WarpTerminal": "dev.warp.Warp-Stable",
        "ghostty": "com.mitchellh.ghostty", "vscode": "com.microsoft.VSCode", "WezTerm": "com.github.wez.wezterm",
        "Hyper": "co.zeit.hyper", "Tabby": "app.tabby", "zed": "dev.zed.Zed",
    ]

    static var frontmostIsTerminal: Bool {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return bundleIDs.contains(id)
    }
}
