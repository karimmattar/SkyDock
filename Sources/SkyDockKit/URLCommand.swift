import Foundation

/// Converts `skydock://` URLs into IPC requests, so Shortcuts, Raycast, Alfred, browsers
/// and scripts (`open "skydock://notify?title=Hi"`) reach the same handlers as the CLI.
///
/// Examples
///   skydock://notify?title=Deploy%20done&body=prod&style=success
///   skydock://timer?duration=25m&label=Focus
///   skydock://timer/stop
///   skydock://awake?minutes=60     skydock://awake/2h      skydock://awake/off     skydock://awake/toggle
///   skydock://open/clipboard       skydock://toggle          skydock://commandbar
///
/// ## Trust
/// Any web page can open a `skydock://` link, so URL requests are treated as untrusted:
/// * Only the commands below are reachable. Nothing that touches files (`shelf.add`) or
///   removes data (`uninstall`) has a URL.
/// * Every request carries `IPCRequest.originParameter = "url"`, which the app uses to refuse
///   what could be used to impersonate another app or lure a click (icons from files or other
///   apps, "Open" links on banners, sounds). A URL cannot set or clear that marker itself.
/// * Parameter count and length are capped (`maxParameters`, `maxValueLength`).
/// * A parameter given twice with different values makes the link ambiguous, so it is refused
///   rather than letting one of the values win silently.
/// * Control characters and text-direction overrides are removed from every value, so a link
///   can't lay out a banner to read as something else.
/// * Live activities and agent sessions made by links get IDs starting with `url:`, so a link
///   can never update, end or add to one that the CLI or an agent hook made. Link-made agent
///   sessions carry no folder: they can't offer to open a path the page chose.
/// * Banner icons are limited to `linkSymbols`.
public enum URLCommand {
    public static let scheme = "skydock"
    /// Query items beyond this are ignored.
    public static let maxParameters = 16
    /// Longer values are cut to this many characters.
    public static let maxValueLength = 1_000
    /// Prefix of every activity and agent-session ID a link creates.
    public static let linkIDPrefix = "url:"
    /// The only SF Symbols a link may put on a banner or live activity: plain status and topic
    /// icons, nothing that looks like the system, a lock, a key or a person.
    public static let linkSymbols: Set<String> = [
        "bell.fill", "bell", "info.circle.fill", "checkmark.circle.fill", "xmark.circle.fill",
        "exclamationmark.triangle.fill", "xmark.octagon.fill", "star.fill", "heart.fill", "flag.fill",
        "bolt.fill", "sparkles", "timer", "clock.fill", "hourglass", "calendar", "cup.and.saucer.fill",
        "terminal", "terminal.fill", "hammer.fill", "wrench.and.screwdriver.fill", "gearshape.2",
        "shippingbox.fill", "arrow.down.circle.fill", "arrow.up.circle.fill", "arrow.triangle.2.circlepath",
        "cloud.fill", "doc.fill", "folder.fill", "music.note", "play.fill", "pause.fill", "trophy.fill",
        "leaf.fill", "flame.fill", "moon.fill", "sun.max.fill", "chart.bar.fill", "cpu", "network",
    ]
    /// Durations a link may ask Keep Awake for, in minutes.
    public static let awakeMinutesRange = 1...1440

    public static func request(from url: URL) -> IPCRequest? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var params: [String: String] = [:]
        for item in (components.queryItems ?? []).prefix(maxParameters) {
            // Names starting with "_" are reserved for the app (see `IPCRequest.originParameter`).
            guard !item.name.isEmpty, !item.name.hasPrefix("_") else { continue }
            let value = plainText(String((item.value ?? "").prefix(maxValueLength)))
            if let earlier = params[item.name], earlier != value { return nil }
            params[item.name] = value
        }
        let host = (components.host ?? "").lowercased()
        let pathParts = components.path.split(separator: "/").map { plainText(String($0.prefix(maxValueLength))).lowercased() }

        guard var request = command(host: host, pathParts: pathParts, params: params) else { return nil }
        request.params[IPCRequest.originParameter] = IPCRequest.Origin.url.rawValue
        return request
    }

    /// `id` marked as made by a link, still within `maxValueLength`.
    static func linkID(_ id: String) -> String {
        linkIDPrefix + String(id.prefix(maxValueLength - linkIDPrefix.count))
    }

    /// `text` without control characters (line breaks and tabs become spaces) and without the
    /// invisible marks that reorder text (right-to-left overrides and isolates).
    public static func plainText(_ text: String) -> String {
        let directionMarks: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                           0x2066, 0x2067, 0x2068, 0x2069]
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if directionMarks.contains(scalar.value) { continue }
            if scalar.properties.generalCategory == .control {
                if scalar == "\n" || scalar == "\r" || scalar == "\t" { scalars.append(" ") }
                continue
            }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    private static func command(host: String, pathParts: [String], params: [String: String]) -> IPCRequest? {
        var params = params
        switch host {
        case "notify", "notification":
            if params["title"] == nil, let first = pathParts.first { params["title"] = first }
            guard let title = params["title"], !title.isEmpty else { return nil }
            return IPCRequest(command: IPCCommand.notify, params: params)
        case "timer", "pomodoro":
            if pathParts.first == "stop" || pathParts.first == "cancel" {
                return IPCRequest(command: IPCCommand.timerStop, params: params)
            }
            if host == "pomodoro" { params["mode"] = "pomodoro" }
            if let duration = params["duration"] ?? params["time"] ?? pathParts.first,
               let seconds = DurationParser.seconds(from: duration) {
                params["seconds"] = String(Int(seconds))
            } else if let minutes = params["minutes"], let m = Double(minutes), m > 0, m.isFinite {
                params["seconds"] = String(Int(min(m, 24 * 60) * 60))
            }
            if params["seconds"] == nil && host != "pomodoro" { return nil }
            return IPCRequest(command: IPCCommand.timerStart, params: params)
        case "awake", "caffeinate":
            if let minutes = params["minutes"] {
                guard let value = Int(minutes), awakeMinutesRange.contains(value) else { return nil }
            }
            if let part = pathParts.first {
                // `skydock://awake/2h` means "on for two hours", like `skydock awake 2h`.
                if !["on", "off", "toggle", "start", "stop"].contains(part),
                   let seconds = DurationParser.seconds(from: part), seconds <= 86_400 {
                    params["mode"] = "on"
                    params["minutes"] = String(Int((seconds / 60).rounded(.up)))
                } else {
                    params["mode"] = part
                }
            }
            if params["mode"] == nil { params["mode"] = "on" }
            return IPCRequest(command: IPCCommand.awake, params: params)
        case "open", "show":
            if let tab = pathParts.first { params["tab"] = tab }
            return IPCRequest(command: IPCCommand.open, params: params)
        case "toggle":
            return IPCRequest(command: IPCCommand.toggle, params: params)
        case "commandbar", "command-bar", "bar", "launcher":
            // Opens the bar only: a web page must not be able to type into it.
            return IPCRequest(command: IPCCommand.commandBar, params: [:])
        case "collapse", "hide":
            return IPCRequest(command: IPCCommand.collapse, params: params)
        case "agent":
            guard params["state"] != nil else { return nil }
            if params["agent"] == nil { params["agent"] = pathParts.first ?? "generic" }
            // A page can't choose a folder for SkyDock to open, or join a real agent's session.
            params["cwd"] = nil
            let session = params["session"].flatMap { $0.isEmpty ? nil : $0 } ?? "link"
            params["session"] = linkID(session)
            return IPCRequest(command: IPCCommand.agent, params: params)
        case "activity":
            if let id = params["id"], !id.isEmpty { params["id"] = linkID(id) }
            let action = pathParts.first ?? "start"
            switch action {
            case "start": return IPCRequest(command: IPCCommand.activityStart, params: params)
            case "update": return IPCRequest(command: IPCCommand.activityUpdate, params: params)
            case "end", "finish", "stop": return IPCRequest(command: IPCCommand.activityEnd, params: params)
            default: return nil
            }
        default:
            return nil
        }
    }
}
