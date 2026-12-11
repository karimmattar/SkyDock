import AppKit
import ImageIO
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
    var tint: Color {
        switch self {
        case .claude: return .claude
        case .codex: return Color(.sRGB, red: 0.55, green: 0.80, blue: 1.0, opacity: 1)
        case .gemini: return Color(.sRGB, red: 0.45, green: 0.60, blue: 1.0, opacity: 1)
        case .cursor: return Color(.sRGB, red: 0.85, green: 0.85, blue: 0.9, opacity: 1)
        case .aider: return Color(.sRGB, red: 0.40, green: 0.85, blue: 0.55, opacity: 1)
        case .opencode: return Color(.sRGB, red: 0.95, green: 0.70, blue: 0.30, opacity: 1)
        case .copilot: return Color(.sRGB, red: 0.75, green: 0.55, blue: 1.0, opacity: 1)
        case .generic: return .white
        }
    }

    var symbol: String {
        switch self {
        case .claude: return "sparkle"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .gemini: return "sparkles"
        case .cursor: return "cursorarrow.rays"
        case .aider: return "hammer"
        case .opencode: return "curlybraces"
        case .copilot: return "airplane"
        case .generic: return "cpu"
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
    /// `~/Library/Application Support/SkyDock`, created once (0700) on first use.
    static let supportDirectory: URL = {
        let url = URL(fileURLWithPath: IPC.supportDirectory())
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
        let deadline = DispatchTime.now() + timeout
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline) {
            if process.isRunning { process.terminate() }
        }
        process.waitUntilExit()
        group.wait()
        return Result(status: process.terminationStatus,
                      stdout: String(decoding: outData, as: UTF8.self),
                      stderr: String(decoding: errData, as: UTF8.self))
    }

    /// Runs a command line through the user's login shell so PATH (Homebrew, nvm…) matches Terminal.
    static func runInLoginShell(_ command: String, timeout: TimeInterval = 120, currentDirectory: String? = nil) -> Result {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        return run(shell, ["-l", "-c", command], timeout: timeout, currentDirectory: currentDirectory ?? NSHomeDirectory())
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

extension NSImage {
    /// Decodes image data at no more than `maxPixelSize` pixels on its longer side, straight
    /// from the compressed data (JPEG is decoded at a reduced scale), shown at half that size
    /// in points for Retina. Album art arrives at up to 3000 × 3000: decoded in full that is
    /// 36 MB, to fill a 96-point square.
    static func downsampled(from data: Data, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
    }
}

/// App icons and names by bundle identifier, looked up once. Rows that show an app's icon
/// render again on every hover; asking Launch Services each time is wasted work, and each
/// lookup makes a new image. Main thread only.
final class AppInfoCache {
    static let shared = AppInfoCache()

    private let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()
    private var names: [String: String] = [:]
    /// Bundle identifiers with no app on this Mac (sources of clipboard items, mostly).
    private var unknown: Set<String> = []

    private func url(for bundleID: String) -> URL? {
        guard !unknown.contains(bundleID) else { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            if unknown.count < 256 { unknown.insert(bundleID) }
            return nil
        }
        return url
    }

    func icon(bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let cached = icons.object(forKey: bundleID as NSString) { return cached }
        guard let url = url(for: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons.setObject(icon, forKey: bundleID as NSString)
        return icon
    }

    func name(bundleID: String?) -> String? {
        guard let bundleID else { return nil }
        if let cached = names[bundleID] { return cached }
        guard let url = url(for: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        if names.count < 256 { names[bundleID] = name }
        return name
    }
}

extension NSWorkspace {
    /// The app's icon, cached (see `AppInfoCache`). Call on the main thread.
    func appIcon(bundleID: String?) -> NSImage? {
        AppInfoCache.shared.icon(bundleID: bundleID)
    }

    /// The app's name, cached (see `AppInfoCache`). Call on the main thread.
    func appName(bundleID: String?) -> String? {
        AppInfoCache.shared.name(bundleID: bundleID)
    }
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
