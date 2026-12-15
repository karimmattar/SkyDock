import Foundation

/// The Agent2Agent protocol (A2A, a2a-protocol.org): the parts SkyDock needs to send tasks to
/// remote agents (a container on a home server, a VPS) and to offer its automations to others.
///
/// Version 1.0 is spoken by default: PascalCase JSON-RPC methods (`SendMessage`), an
/// `A2A-Version: 1.0` header, parts without a `kind` (`{"text": …}`) and `TASK_STATE_*` states.
/// Agents whose card says 0.x get the earlier dialect (`message/send`, `kind: "text"`).
public enum A2A {
    public enum Dialect: String, Codable, Sendable {
        case v1 = "1.0"
        case v03 = "0.3"

        public var sendMessage: String { self == .v1 ? "SendMessage" : "message/send" }
        public var sendStreamingMessage: String { self == .v1 ? "SendStreamingMessage" : "message/stream" }
        public var getTask: String { self == .v1 ? "GetTask" : "tasks/get" }
        public var cancelTask: String { self == .v1 ? "CancelTask" : "tasks/cancel" }

        /// Headers every request carries.
        public var headers: [(String, String)] {
            self == .v1 ? [("A2A-Version", "1.0")] : []
        }

        public init(protocolVersion: String?) {
            guard let v = protocolVersion, !v.isEmpty else { self = .v1; return }
            self = v.hasPrefix("0.") ? .v03 : .v1
        }

        /// The other dialect, for agents that answer "method not found".
        public var other: Dialect { self == .v1 ? .v03 : .v1 }
    }

    public static let wellKnownPaths = ["/.well-known/agent-card.json", "/.well-known/agent.json"]

    /// Card URLs to try for what someone typed: the URL itself if it names a JSON file,
    /// otherwise the well-known paths on its host.
    public static func cardURLs(for input: String) -> [URL] {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil else { return [] }
        if url.path.hasSuffix(".json") { return [url] }
        var base = trimmed
        while base.hasSuffix("/") { base.removeLast() }
        return wellKnownPaths.compactMap { URL(string: base + $0) }
    }

    /// Why SkyDock won't send a remote agent's token to the endpoint its card names, or nil when
    /// it's fine. The card is fetched with the token too, so a card could otherwise send it
    /// anywhere: the endpoint must be on the card's site (the same host, or one a subdomain of
    /// the other), must not drop from https to http, and must not point at this Mac or the local
    /// network unless the card itself is there.
    public static func endpointProblem(_ endpoint: String, cardURL: URL) -> String? {
        guard let url = URL(string: endpoint), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return "The Agent Card names an endpoint that isn't an http(s) address."
        }
        let cardHost = cardURL.host?.lowercased() ?? ""
        if cardURL.scheme?.lowercased() == "https", scheme != "https" {
            return "The Agent Card at \(cardHost) sends requests over plain http. SkyDock only follows it over https."
        }
        if isPrivateHost(host), !isPrivateHost(cardHost) {
            return "The Agent Card at \(cardHost) points at this Mac or the local network (\(host)). SkyDock doesn't follow that."
        }
        let sameSite = host == cardHost || host.hasSuffix("." + cardHost) || cardHost.hasSuffix("." + host)
        guard sameSite, host.contains(".") || host == cardHost else {
            return "The Agent Card at \(cardHost) sends requests to another site (\(host)). If you trust it, add the agent by that address instead."
        }
        return nil
    }

    /// Loopback, link-local, private-range and `.local` hosts.
    public static func isPrivateHost(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host == "::1" { return true }
        if host.contains(":"), host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (0, _), (169, 254), (192, 168): return true
        case (172, 16...31), (100, 64...127): return true
        default: return false
        }
    }

    public struct AgentCard: Equatable, Sendable {
        public var name: String
        public var description: String?
        public var version: String?
        /// The JSON-RPC endpoint.
        public var endpointURL: String
        public var dialect: Dialect
        public var streaming: Bool
        public var skills: [Skill]

        public struct Skill: Equatable, Sendable {
            public var id: String
            public var name: String
            public var description: String?
        }
    }

    /// Reads an Agent Card (1.0: `supportedInterfaces`; 0.3: top-level `url`). Picks the
    /// JSON-RPC interface. Nil when the card offers no JSON-RPC endpoint.
    public static func parseCard(_ json: JSONValue, cardURL: URL) -> AgentCard? {
        guard let name = json["name"]?.stringValue else { return nil }
        var endpoint: String?
        var protocolVersion: String?
        if let interfaces = json["supportedInterfaces"]?.arrayValue {
            let jsonRPC = interfaces.first { ($0["protocolBinding"]?.stringValue ?? "").uppercased() == "JSONRPC" }
            endpoint = jsonRPC?["url"]?.stringValue
            protocolVersion = jsonRPC?["protocolVersion"]?.stringValue ?? "1.0"
        }
        if endpoint == nil, let url = json["url"]?.stringValue {
            let transport = json["preferredTransport"]?.stringValue?.uppercased() ?? "JSONRPC"
            let additional = json["additionalInterfaces"]?.arrayValue?
                .first { ($0["transport"]?.stringValue ?? "").uppercased() == "JSONRPC" }?["url"]?.stringValue
            endpoint = transport == "JSONRPC" ? url : additional
            protocolVersion = json["protocolVersion"]?.stringValue ?? "0.3"
        }
        guard var endpointString = endpoint else { return nil }
        // Relative endpoints are resolved against the card's address.
        if !endpointString.lowercased().hasPrefix("http"), let resolved = URL(string: endpointString, relativeTo: cardURL) {
            endpointString = resolved.absoluteString
        }
        let skills = (json["skills"]?.arrayValue ?? []).compactMap { s -> AgentCard.Skill? in
            guard let id = s["id"]?.stringValue else { return nil }
            return AgentCard.Skill(id: id, name: s["name"]?.stringValue ?? id, description: s["description"]?.stringValue)
        }
        return AgentCard(name: name, description: json["description"]?.stringValue, version: json["version"]?.stringValue,
                         endpointURL: endpointString, dialect: Dialect(protocolVersion: protocolVersion),
                         streaming: json[path: "capabilities", "streaming"]?.boolValue ?? false, skills: skills)
    }

    // MARK: Messages

    public static func userMessage(text: String, messageID: String = UUID().uuidString.lowercased(),
                                   contextID: String?, taskID: String?, dialect: Dialect) -> JSONValue {
        switch dialect {
        case .v1:
            return .object(dropNils: [
                ("messageId", .string(messageID)),
                ("role", "ROLE_USER"),
                ("parts", [["text": .string(text)]]),
                ("contextId", contextID.map(JSONValue.string)),
                ("taskId", taskID.map(JSONValue.string)),
            ])
        case .v03:
            return .object(dropNils: [
                ("kind", "message"),
                ("messageId", .string(messageID)),
                ("role", "user"),
                ("parts", [["kind": "text", "text": .string(text)]]),
                ("contextId", contextID.map(JSONValue.string)),
                ("taskId", taskID.map(JSONValue.string)),
            ])
        }
    }

    /// Params for sending a message. `blocking` waits for the task to finish (or need input).
    public static func sendParams(message: JSONValue, blocking: Bool, dialect: Dialect) -> JSONValue {
        switch dialect {
        case .v1:
            return ["message": message, "configuration": ["returnImmediately": .bool(!blocking), "acceptedOutputModes": ["text/plain", "application/json"]]]
        case .v03:
            return ["message": message, "configuration": ["blocking": .bool(blocking), "acceptedOutputModes": ["text/plain", "application/json"]]]
        }
    }

    public static func taskIDParams(_ id: String) -> JSONValue { ["id": .string(id)] }

    public enum TaskState: String, Codable, Sendable {
        case submitted, working, inputRequired = "input-required", completed, canceled, failed, rejected
        case authRequired = "auth-required", unknown

        /// Reads `TASK_STATE_WORKING` (1.0) and `working` / `input-required` (0.3).
        public init(raw: String?) {
            var s = (raw ?? "").lowercased()
            if s.hasPrefix("task_state_") { s = String(s.dropFirst("task_state_".count)) }
            s = s.replacingOccurrences(of: "_", with: "-")
            switch s {
            case "submitted": self = .submitted
            case "working": self = .working
            case "input-required": self = .inputRequired
            case "completed": self = .completed
            case "canceled", "cancelled": self = .canceled
            case "failed": self = .failed
            case "rejected": self = .rejected
            case "auth-required": self = .authRequired
            default: self = .unknown
            }
        }

        public var isTerminal: Bool { [.completed, .canceled, .failed, .rejected].contains(self) }
        /// The task won't move until someone acts (answers, signs in).
        public var isInterrupted: Bool { self == .inputRequired || self == .authRequired }

        public func wireValue(_ dialect: Dialect) -> String {
            switch dialect {
            case .v1:
                return "TASK_STATE_" + rawValue.uppercased().replacingOccurrences(of: "-", with: "_")
            case .v03:
                return rawValue
            }
        }
    }

    /// Text of message or artifact parts: text parts as they are, data parts as JSON, files by name.
    public static func text(ofParts parts: [JSONValue]?) -> String {
        (parts ?? []).compactMap { part -> String? in
            if let text = part["text"]?.stringValue { return text }
            if let data = part["data"] { return data.compactText }
            if let name = part["filename"]?.stringValue ?? part[path: "file", "name"]?.stringValue { return "[\(name)]" }
            if let url = part["url"]?.stringValue ?? part[path: "file", "uri"]?.stringValue { return "[\(url)]" }
            return nil
        }.joined(separator: "\n")
    }

    public struct TaskSnapshot: Equatable, Sendable {
        public var id: String
        public var contextID: String?
        public var state: TaskState
        public var statusText: String?
        public var artifacts: [(id: String, text: String)]

        public static func == (a: TaskSnapshot, b: TaskSnapshot) -> Bool {
            a.id == b.id && a.contextID == b.contextID && a.state == b.state && a.statusText == b.statusText
                && a.artifacts.map(\.id) == b.artifacts.map(\.id) && a.artifacts.map(\.text) == b.artifacts.map(\.text)
        }
    }

    static func task(from t: JSONValue) -> TaskSnapshot? {
        guard let id = t["id"]?.stringValue else { return nil }
        let statusText = t[path: "status", "message"].map { text(ofParts: $0["parts"]?.arrayValue) }
        let artifacts = (t["artifacts"]?.arrayValue ?? []).map { a in
            (id: a["artifactId"]?.stringValue ?? UUID().uuidString, text: text(ofParts: a["parts"]?.arrayValue))
        }
        return TaskSnapshot(id: id, contextID: t["contextId"]?.stringValue, state: TaskState(raw: t[path: "status", "state"]?.stringValue),
                            statusText: statusText?.isEmpty == true ? nil : statusText, artifacts: artifacts)
    }

    public enum Event: Equatable, Sendable {
        case task(TaskSnapshot)
        case message(text: String, contextID: String?, taskID: String?)
        case status(taskID: String, contextID: String?, state: TaskState, text: String?)
        case artifact(taskID: String, artifactID: String, text: String, append: Bool)
    }

    /// Reads a `SendMessage` result or one streamed event.
    public static func parseEvent(_ r: JSONValue) -> Event? {
        // 1.0: exactly one member names the kind.
        if let t = r["task"], let snapshot = task(from: t) { return .task(snapshot) }
        if let m = r["message"], m.objectValue != nil, m["parts"] != nil {
            return .message(text: text(ofParts: m["parts"]?.arrayValue), contextID: m["contextId"]?.stringValue, taskID: m["taskId"]?.stringValue)
        }
        if let s = r["statusUpdate"] { return status(from: s) }
        if let a = r["artifactUpdate"] { return artifact(from: a) }
        // 0.3: a `kind` discriminator on the object itself.
        switch r["kind"]?.stringValue {
        case "task": return task(from: r).map(Event.task)
        case "message":
            return .message(text: text(ofParts: r["parts"]?.arrayValue), contextID: r["contextId"]?.stringValue, taskID: r["taskId"]?.stringValue)
        case "status-update": return status(from: r)
        case "artifact-update": return artifact(from: r)
        default:
            // A bare task object (some servers omit `kind`).
            if r["status"] != nil, let snapshot = task(from: r) { return .task(snapshot) }
            return nil
        }
    }

    static func status(from s: JSONValue) -> Event? {
        guard let taskID = s["taskId"]?.stringValue else { return nil }
        let text = s[path: "status", "message"].map { A2A.text(ofParts: $0["parts"]?.arrayValue) }
        return .status(taskID: taskID, contextID: s["contextId"]?.stringValue, state: TaskState(raw: s[path: "status", "state"]?.stringValue),
                       text: text?.isEmpty == true ? nil : text)
    }

    static func artifact(from a: JSONValue) -> Event? {
        guard let taskID = a["taskId"]?.stringValue, let artifact = a["artifact"] else { return nil }
        return .artifact(taskID: taskID, artifactID: artifact["artifactId"]?.stringValue ?? "artifact",
                         text: text(ofParts: artifact["parts"]?.arrayValue), append: a["append"]?.boolValue ?? false)
    }

    // MARK: Server side

    /// A task object for SkyDock's own A2A server.
    public static func taskJSON(id: String, contextID: String, state: TaskState, message: String?,
                                artifactText: String?, dialect: Dialect) -> JSONValue {
        let statusMessage: JSONValue? = message.map {
            dialect == .v1
                ? ["messageId": .string(UUID().uuidString.lowercased()), "role": "ROLE_AGENT", "parts": [["text": .string($0)]]]
                : ["kind": "message", "messageId": .string(UUID().uuidString.lowercased()), "role": "agent",
                   "parts": [["kind": "text", "text": .string($0)]]]
        }
        var status: JSONValue = ["state": .string(state.wireValue(dialect)), "timestamp": .string(ISO8601DateFormatter().string(from: Date()))]
        if let statusMessage { status = status.setting("message", to: statusMessage) }
        var task: JSONValue = ["id": .string(id), "contextId": .string(contextID), "status": status]
        if dialect == .v03 { task = task.setting("kind", to: "task") }
        if let artifactText {
            let part: JSONValue = dialect == .v1 ? ["text": .string(artifactText)] : ["kind": "text", "text": .string(artifactText)]
            task = task.setting("artifacts", to: [["artifactId": "result", "name": "result", "parts": [part]]])
        }
        return task
    }
}

/// Reads Server-Sent Events line by line and returns each event's `data`.
public struct SSEParser: Sendable {
    private var data: [String] = []

    public init() {}

    /// Feed one line (without its line break). Returns an event's data when a blank line ends it.
    public mutating func feed(_ line: String) -> String? {
        if line.isEmpty {
            guard !data.isEmpty else { return nil }
            let payload = data.joined(separator: "\n")
            data.removeAll()
            return payload
        }
        if line.hasPrefix(":") { return nil }
        if line.hasPrefix("data:") {
            var value = String(line.dropFirst(5))
            if value.hasPrefix(" ") { value.removeFirst() }
            data.append(value)
        }
        return nil
    }

    /// Whatever was left when the stream ended.
    public mutating func finish() -> String? {
        feed("")
    }
}
