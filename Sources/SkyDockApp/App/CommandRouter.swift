import AppKit
import SwiftUI
import SkyDockKit

/// Executes IPC requests from the `skydock` CLI, shell integration, agent hooks and
/// `skydock://` URLs. Always called on the main thread.
///
/// Requests from URLs (`request.origin == .url`) may come from any web page, so they can't
/// show images from files or other apps' icons (which could impersonate another app), use
/// symbols outside `URLCommand.linkSymbols`, add an "Open" link to a banner, play sounds or
/// haptics, open the Mirror tab (it turns the camera on), or leave a row selected in the
/// Command Bar for a stray Return. See `URLCommand`.
final class CommandRouter {
    private unowned let services: AppServices
    private var taskStarts: [String: Date] = [:]

    init(services: AppServices) {
        self.services = services
    }

    func handle(_ request: IPCRequest) -> IPCResponse {
        let p = request.params
        let trusted = request.origin == .socket
        /// A text parameter, cut to `limit` characters so no request can flood the island.
        func text(_ key: String, limit: Int = 120) -> String? { p[key].map { String($0.prefix(limit)) } }
        switch request.command {
        case IPCCommand.ping:
            return .success("pong", data: ["version": SkyDockInfo.version])

        case IPCCommand.status:
            return .success(nil, data: statusData())

        case IPCCommand.notify:
            guard let title = p["title"]?.trimmed, !title.isEmpty else { return .failure("Missing title") }
            let style = NotifyStyle(loose: p["style"] ?? "info")
            var banner = Banner(leading: leading(icon: p["icon"], style: style, trusted: trusted),
                                title: String(title.prefix(120)),
                                body: p["body"].map { String($0.prefix(400)) },
                                style: style,
                                duration: min(max(Double(p["duration"] ?? "") ?? 4, 1), 60))
            if trusted, let urlString = p["url"], let url = URL(string: urlString),
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                banner.actionTitle = "Open"
                banner.action = .openURL(url)
            }
            services.activities.post(banner)
            if trusted, p["sound"] == "1" || p["sound"] == "true" {
                Feedback.sound(style == .error ? "Basso" : "Glass", enabled: true)
            }
            return .success()

        case IPCCommand.activityStart:
            guard let id = p["id"]?.trimmed, !id.isEmpty else { return .failure("Missing id") }
            let now = Date()
            taskStarts[id] = now
            services.activities.set(LiveActivity(id: "task:\(id)", kind: .task,
                                                 leading: leading(icon: p["icon"] ?? "terminal", style: .info, trusted: trusted),
                                                 trailing: .elapsed(since: now, .brandSky),
                                                 title: text("title"), subtitle: text("subtitle"), tab: nil),
                                    lifetime: 6 * 3600)
            return .success()

        case IPCCommand.activityUpdate:
            guard let id = p["id"]?.trimmed, !id.isEmpty else { return .failure("Missing id") }
            let key = "task:\(id)"
            var activity = services.activities.activity(id: key)
                ?? LiveActivity(id: key, kind: .task, leading: leading(icon: p["icon"] ?? "gearshape.2", style: .info, trusted: trusted),
                                trailing: .spinner(.brandSky), title: text("title"), subtitle: nil, tab: nil)
            if let title = text("title") { activity.title = title }
            if let subtitle = text("subtitle") { activity.subtitle = subtitle }
            if let progress = p["progress"].flatMap(Double.init) {
                activity.trailing = .progress(min(max(progress, 0), 1), .brandSky)
            }
            services.activities.set(activity, lifetime: 6 * 3600)
            return .success()

        case IPCCommand.activityEnd:
            guard let id = p["id"]?.trimmed, !id.isEmpty else { return .failure("Missing id") }
            let key = "task:\(id)"
            let existing = services.activities.activity(id: key)
            services.activities.remove(id: key)
            let started = taskStarts.removeValue(forKey: id)
            let status = (p["status"] ?? "success").lowercased()
            let title = text("title") ?? existing?.title ?? "Task"
            let style: NotifyStyle = status == "failure" || status == "failed" || status == "error"
                ? .error : (status == "cancelled" ? .warning : .success)
            var message = text("message", limit: 400)
            if message == nil, let started { message = "Finished in \(Format.duration(Date().timeIntervalSince(started)))" }
            services.activities.post(Banner(key: key,
                                            leading: .symbol(style == .error ? "xmark.circle.fill" : (style == .warning ? "stop.circle.fill" : "checkmark.circle.fill"),
                                                             Color.style(style)),
                                            title: title, body: message, style: style,
                                            duration: style == .error ? 8 : 5))
            // Links (any web page) can't play sounds; the CLI and shell integration can.
            if trusted {
                Feedback.sound(style == .error ? "Basso" : "Glass", enabled: services.settings.prefs.soundEffects)
            }
            return .success()

        case IPCCommand.agent:
            // Only from this Mac's hooks: a web page can't make an agent look like it needs you.
            guard trusted else { return .failure("Agent events come from agent hooks only") }
            guard let event = AgentEvent(ipcParams: p) else { return .failure("Invalid agent event") }
            services.agents.handle(event)
            return .success()

        case IPCCommand.commandFinished:
            commandFinished(p)
            return .success()

        case IPCCommand.timerStart:
            if p["mode"] == "pomodoro" {
                services.timers.startPomodoro()
                return .success("Pomodoro started")
            }
            guard let seconds = p["seconds"].flatMap(Double.init), seconds > 0, seconds <= 24 * 3600 else {
                return .failure("Invalid duration")
            }
            services.timers.start(seconds: seconds, label: p["label"])
            return .success("Timer set for \(Format.duration(seconds))")

        case IPCCommand.timerStop:
            services.timers.stop()
            return .success("Timer stopped")

        case IPCCommand.awake:
            let mode = (p["mode"] ?? "toggle").lowercased()
            // At most a week from the CLI; links are held to a day before they get here.
            let minutes = p["minutes"].flatMap(Int.init).map { min(max($0, 1), 7 * 24 * 60) }
            switch mode {
            case "on", "start", "1", "true":
                services.awake.start(minutes: minutes)
            case "off", "stop", "0", "false":
                services.awake.stop()
            default:
                if services.awake.isActive { services.awake.stop() } else { services.awake.start(minutes: minutes) }
            }
            return .success(services.awake.isActive ? "Keep awake on" : "Keep awake off")

        case IPCCommand.open:
            let tab = p["tab"].flatMap(DockTab.parse)
            if p["tab"] != nil && tab == nil { return .failure("Unknown tab") }
            if !trusted && tab == .mirror { return .failure("Links can't open the Mirror tab") }
            services.dock.expand(tab: tab)
            return .success()

        case IPCCommand.toggle:
            let tab = p["tab"].flatMap(DockTab.parse)
            if !trusted && tab == .mirror { return .failure("Links can't open the Mirror tab") }
            services.dock.toggle(tab: tab)
            return .success()

        case IPCCommand.collapse:
            services.dock.collapse()
            return .success()

        case IPCCommand.commandBar:
            services.showCommandBar(query: trusted ? p["query"] : nil, fromLink: !trusted)
            return .success()

        case IPCCommand.shelfAdd:
            let urls = (p["paths"] ?? "")
                .split(separator: "\n")
                .map { URL(fileURLWithPath: String($0)).standardizedFileURL }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !urls.isEmpty else { return .failure("No existing files given") }
            services.shelf.add(urls)
            return .success("Added \(urls.count) item(s) to the shelf")

        case IPCCommand.hud:
            let value = Float(p["value"] ?? "") ?? 0.5
            if (p["kind"] ?? "volume") == "brightness" {
                services.hud.showBrightness(min(max(value, 0), 1))
            } else {
                services.hud.showVolume(min(max(value, 0), 1), muted: p["muted"] == "1")
            }
            return .success()

        case IPCCommand.uninstall:
            let mode: UninstallService.Mode = p["mode"] == "erase" ? .erase : .uninstall
            services.requestUninstall(mode)
            return .success("Confirm in SkyDock's Settings window. Nothing is removed until you do.")

        default:
            return .failure("Unknown command '\(request.command)'")
        }
    }

    // MARK: Helpers

    /// `icon` may be an SF Symbol name, an app bundle identifier or an absolute image path.
    /// Untrusted requests (from URLs) only get SF Symbols.
    private func leading(icon: String?, style: NotifyStyle, trusted: Bool) -> ActivityLeading {
        let tint = Color.style(style)
        guard let icon = icon?.trimmed, !icon.isEmpty else {
            switch style {
            case .success: return .symbol("checkmark.circle.fill", tint)
            case .warning: return .symbol("exclamationmark.triangle.fill", tint)
            case .error: return .symbol("xmark.octagon.fill", tint)
            case .info: return .symbol("bell.fill", tint)
            }
        }
        guard trusted else {
            return .symbol(URLCommand.linkSymbols.contains(icon) ? icon : "bell.fill", tint)
        }
        if NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil {
            return .symbol(icon, tint)
        }
        if icon.hasPrefix("/"), let image = NSImage(contentsOfFile: icon) {
            return .image(image)
        }
        if icon.contains("."), let image = NSWorkspace.shared.appIcon(bundleID: icon) {
            return .image(image)
        }
        return .symbol("bell.fill", tint)
    }

    private func commandFinished(_ p: [String: String]) {
        let status = Int(p["status"] ?? "0") ?? 0
        let seconds = Double(p["seconds"] ?? "0") ?? 0
        let command = p["command"] ?? "Command"
        let terminalBundle = p["termBundle"] ?? p["term"].flatMap { TerminalApps.termProgramToBundle[$0] }

        if services.settings.prefs.commandNotifyOnlyWhenUnfocused,
           let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
            if let terminalBundle, front == terminalBundle { return }
            if terminalBundle == nil, TerminalApps.bundleIDs.contains(front) { return }
        }
        // Ctrl-C (130) is the user's own doing; not worth a banner.
        if status == 130 { return }

        let success = status == 0
        let project = p["cwd"].map { ($0 as NSString).lastPathComponent }
        var body = success ? "Finished in \(Format.duration(seconds))" : "Exit \(status) after \(Format.duration(seconds))"
        if let project, !project.isEmpty { body += " · \(project)" }
        var banner = Banner(key: "command",
                            leading: .symbol(success ? "checkmark.circle.fill" : "xmark.circle.fill",
                                             success ? .success : .failure),
                            title: command, body: body, style: success ? .success : .error,
                            duration: success ? 5 : 8)
        if let terminalBundle {
            banner.actionTitle = "Show"
            banner.action = .custom("activate:\(terminalBundle)")
        }
        services.activities.post(banner)
        Feedback.sound(success ? "Glass" : "Basso", enabled: services.settings.prefs.soundEffects)
    }

    private func statusData() -> [String: String] {
        var data: [String: String] = [
            "version": SkyDockInfo.version,
            "island": services.dock.isExpanded ? "expanded (\(services.dock.selectedTab.rawValue))" : "collapsed",
            "displays": String(services.coordinator?.controllers.count ?? 0),
            "activities": String((services.activities.current == nil ? 0 : 1) + services.activities.others.count),
            "keepAwake": services.awake.isActive ? "on" : "off",
            "clipboardItems": String(services.clipboard.items.count),
            "shelfItems": String(services.shelf.items.count),
            "agentSessions": String(services.agents.sessions.count),
            "agentChats": String(services.hub.chats.count),
        ]
        if let current = services.activities.current {
            data["current"] = [current.kind.rawValue, current.title].compactMap { $0 }.joined(separator: ": ")
        }
        if let info = services.nowPlaying.info {
            data["nowPlaying"] = "\(info.title) — \(info.artist)" + (info.isPlaying ? "" : " (paused)")
        }
        if let countdown = services.timers.countdown {
            data["timer"] = "\(countdown.label): \(Format.clock(countdown.remaining(at: Date())))"
        }
        return data
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
