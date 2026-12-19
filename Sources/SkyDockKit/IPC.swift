import Foundation

/// Wire protocol between the `skydock` CLI (or any script) and the running app.
///
/// Transport: a Unix domain socket owned by the user (mode 0600) at
/// `~/Library/Application Support/SkyDock/ipc.sock`. One request per connection,
/// newline-terminated JSON in both directions. The same request shape is produced by
/// `skydock://` URLs so the CLI, Shortcuts, Raycast/Alfred and scripts share one API.
public enum IPC {
    public static let directoryName = "SkyDock"
    public static let socketFileName = "ipc.sock"
    public static let maxMessageBytes = 256 * 1024
    /// The wire protocol's version. Raise it only for a change an older app would misread;
    /// adding a command or an optional parameter doesn't need it. Requests without a version
    /// come from 2.0 and earlier, `skydock://` links and scripts, and count as version 1.
    public static let protocolVersion = 1

    /// Resolves the socket path. `SKYDOCK_SOCKET` overrides it (used by tests).
    public static func socketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> String {
        if let override = environment["SKYDOCK_SOCKET"], !override.isEmpty { return override }
        return supportDirectory(home: home) + "/" + socketFileName
    }

    public static func supportDirectory(home: String = NSHomeDirectory()) -> String {
        home + "/Library/Application Support/" + directoryName
    }
}

/// Every command understood by the app. Kept as constants so the CLI, URL scheme and
/// server stay in sync (and so typos are compile errors).
public enum IPCCommand {
    public static let ping = "ping"
    public static let status = "status"
    public static let notify = "notify"
    public static let activityStart = "activity.start"
    public static let activityUpdate = "activity.update"
    public static let activityEnd = "activity.end"
    /// A coding agent's terminal session changed state (`skydock agent-hook`).
    public static let agent = "agent"
    public static let commandFinished = "command.finished"
    public static let timerStart = "timer.start"
    public static let timerStop = "timer.stop"
    public static let awake = "awake"
    public static let open = "open"
    public static let toggle = "toggle"
    public static let collapse = "collapse"
    public static let shelfAdd = "shelf.add"
    public static let hud = "hud"
    /// Opens the confirmation for uninstalling (or, with `mode=erase`, erasing all data). Never
    /// removes anything by itself, and on purpose has no `skydock://` URL: only local tools
    /// that can reach the socket may ask.
    public static let uninstall = "uninstall"
    /// Opens the Command Bar; from the socket, `query` pre-fills the search.
    public static let commandBar = "commandbar"

    public static let all: Set<String> = [
        ping, status, notify, activityStart, activityUpdate, activityEnd, agent, commandFinished,
        timerStart, timerStop, awake, open, toggle, collapse, shelfAdd, hud, uninstall, commandBar,
    ]
}

public struct IPCRequest: Codable, Equatable {
    /// Where a request came from. Requests from the socket are as trusted as the user's own
    /// shell; requests from `skydock://` URLs may come from any web page (see `URLCommand`).
    public enum Origin: String {
        case socket, url
    }

    /// Reserved parameter carrying the `Origin`. Only `URLCommand` sets it; the server never
    /// trusts its absence on a URL request because URLs can't reach the socket.
    public static let originParameter = "_origin"

    public var command: String
    public var params: [String: String]
    /// `IPC.protocolVersion` of the sender; nil means 1.
    public var version: Int?

    enum CodingKeys: String, CodingKey {
        case command, params
        case version = "v"
    }

    public init(command: String, params: [String: String] = [:], version: Int? = nil) {
        self.command = command
        self.params = params
        self.version = version
    }

    /// Nil when this app can serve the request, or the reason it can't.
    public var unsupportedVersionMessage: String? {
        let version = self.version ?? 1
        guard version > IPC.protocolVersion || version < 1 else { return nil }
        return "This skydock tool speaks a newer protocol (\(version)) than the running SkyDock (\(IPC.protocolVersion)). Update SkyDock."
    }

    /// `.url` for requests built from `skydock://` links, `.socket` otherwise.
    public var origin: Origin {
        params[Self.originParameter].flatMap(Origin.init(rawValue:)) ?? .socket
    }

    public func encodedLine() throws -> Data {
        var data = try IPCCoding.encoder.encode(self)
        data.append(0x0A)
        return data
    }

    public static func decode(line: Data) throws -> IPCRequest {
        try IPCCoding.decoder.decode(IPCRequest.self, from: line.trimmingTrailingNewlines())
    }
}

public struct IPCResponse: Codable, Equatable {
    public var ok: Bool
    public var message: String?
    public var data: [String: String]?

    public init(ok: Bool, message: String? = nil, data: [String: String]? = nil) {
        self.ok = ok
        self.message = message
        self.data = data
    }

    public static func success(_ message: String? = nil, data: [String: String]? = nil) -> IPCResponse {
        IPCResponse(ok: true, message: message, data: data)
    }

    public static func failure(_ message: String) -> IPCResponse {
        IPCResponse(ok: false, message: message)
    }

    public func encodedLine() throws -> Data {
        var data = try IPCCoding.encoder.encode(self)
        data.append(0x0A)
        return data
    }

    public static func decode(line: Data) throws -> IPCResponse {
        try IPCCoding.decoder.decode(IPCResponse.self, from: line.trimmingTrailingNewlines())
    }
}

/// Shared coders: `JSONEncoder`/`JSONDecoder` are safe to use from several threads once
/// configured, and creating them for every message is measurable on a busy socket.
enum IPCCoding {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder = JSONDecoder()
}

/// Visual style of a transient notification shown in the notch.
public enum NotifyStyle: String, Codable, CaseIterable {
    case info, success, warning, error

    public init(loose value: String?) {
        switch value?.lowercased() {
        case "success", "ok", "pass", "passed", "done": self = .success
        case "warning", "warn": self = .warning
        case "error", "fail", "failed", "failure": self = .error
        default: self = .info
        }
    }
}

extension Data {
    func trimmingTrailingNewlines() -> Data {
        var end = endIndex
        while end > startIndex, self[index(before: end)] == 0x0A || self[index(before: end)] == 0x0D {
            end = index(before: end)
        }
        return self[startIndex..<end]
    }
}
