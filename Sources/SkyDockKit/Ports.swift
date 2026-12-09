import Foundation

/// A TCP port in LISTEN state owned by one of the user's processes.
public struct ListeningPort: Hashable, Identifiable {
    public var id: String { "\(pid):\(port)" }
    public let pid: Int32
    public let command: String
    public let port: Int
    /// Bound address: `*`, `127.0.0.1`, `[::1]`, …
    public let address: String
    public let user: String?

    public init(pid: Int32, command: String, port: Int, address: String, user: String? = nil) {
        self.pid = pid
        self.command = command
        self.port = port
        self.address = address
        self.user = user
    }

    /// Reachable from other machines (bound to all interfaces or a non-loopback IP).
    public var isExposed: Bool {
        !(address.hasPrefix("127.") || address == "[::1]" || address == "localhost" || address == "::1")
    }

    public var localURL: URL? { URL(string: "http://localhost:\(port)") }

    /// Friendly hint about what usually listens on this port.
    public var serviceHint: String? { PortCatalog.hint(port: port, command: command) }

    /// macOS system daemons that are not interesting to developers.
    public var isSystemService: Bool { PortCatalog.isSystemProcess(command) }
}

public enum LsofParser {
    /// Arguments for `/usr/sbin/lsof` that produce the machine-readable format parsed below.
    public static let arguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-FpcLn", "+c", "0"]

    /// Parses `lsof -F pcLn` output. Records are prefixed by a field character:
    /// `p` pid, `c` command, `L` login, `f` fd, `n` name (address:port).
    public static func parse(_ output: String) -> [ListeningPort] {
        var results: [ListeningPort] = []
        var seen = Set<String>()
        var pid: Int32 = 0
        var command = ""
        var user: String?

        for line in output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            guard let field = line.first else { continue }
            let value = String(line.dropFirst())
            switch field {
            case "p":
                pid = Int32(value) ?? 0
                command = ""
                user = nil
            case "c":
                command = value
            case "L":
                user = value
            case "n":
                guard let (address, port) = splitAddress(value) else { continue }
                let key = "\(pid):\(port)"
                guard pid > 0, seen.insert(key).inserted else { continue }
                results.append(ListeningPort(pid: pid, command: command, port: port, address: address, user: user))
            default:
                continue
            }
        }
        return results.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    /// Splits `*:3000`, `127.0.0.1:5432`, `[::1]:8080` into address and port.
    /// Lines describing connections (`a->b`) are ignored.
    static func splitAddress(_ name: String) -> (String, Int)? {
        guard !name.contains("->"), let colon = name.lastIndex(of: ":") else { return nil }
        let address = String(name[name.startIndex..<colon])
        guard let port = Int(name[name.index(after: colon)...]), port > 0, port < 65536 else { return nil }
        return (address.isEmpty ? "*" : address, port)
    }
}

public enum PortCatalog {
    static let wellKnown: [Int: String] = [
        80: "HTTP", 443: "HTTPS", 1313: "Hugo", 1420: "Tauri", 1433: "SQL Server", 2375: "Docker",
        3000: "Dev server", 3001: "Dev server", 3306: "MySQL", 4000: "Dev server", 4200: "Angular",
        4321: "Astro", 5000: "Flask / dev", 5173: "Vite", 5174: "Vite", 5432: "PostgreSQL", 5555: "Prisma Studio",
        6006: "Storybook", 6379: "Redis", 7700: "Meilisearch", 8000: "HTTP dev", 8080: "HTTP dev",
        8081: "Metro", 8443: "HTTPS dev", 8888: "Jupyter", 9000: "Dev server", 9090: "Prometheus",
        9200: "Elasticsearch", 9229: "Node inspector", 11434: "Ollama", 19000: "Expo", 27017: "MongoDB",
        5672: "RabbitMQ", 15672: "RabbitMQ UI", 8983: "Solr", 9092: "Kafka", 2181: "ZooKeeper",
        8787: "Wrangler", 54321: "Supabase", 54322: "Supabase DB", 4566: "LocalStack", 7233: "Temporal",
    ]

    static let commandHints: [(String, String)] = [
        ("postgres", "PostgreSQL"), ("redis", "Redis"), ("mongod", "MongoDB"), ("mysqld", "MySQL"),
        ("ollama", "Ollama"), ("docker", "Docker"), ("com.docker", "Docker"), ("vite", "Vite"),
        ("next", "Next.js"), ("node", "Node.js"), ("bun", "Bun"), ("deno", "Deno"), ("python", "Python"),
        ("ruby", "Ruby"), ("rails", "Rails"), ("java", "Java"), ("php", "PHP"), ("nginx", "nginx"),
        ("caddy", "Caddy"), ("httpd", "Apache"), ("code helper", "VS Code"), ("cursor", "Cursor"),
    ]

    /// Processes that belong to macOS itself (AirPlay receiver, Handoff, sharing…).
    static let systemProcesses: Set<String> = [
        "controlcenter", "controlce", "rapportd", "sharingd", "airplayxpchelper", "identityservicesd",
        "launchd", "mdnsresponder", "remoted", "screensharingd", "apsd", "netbiosd", "cupsd", "kdc",
        "sshd-keygen-wrapper", "universalaccessd", "wifiagent", "commcenter",
    ]

    public static func hint(port: Int, command: String) -> String? {
        let lower = command.lowercased()
        for (needle, label) in commandHints where lower.contains(needle) {
            return label
        }
        return wellKnown[port]
    }

    public static func isSystemProcess(_ command: String) -> Bool {
        systemProcesses.contains(command.lowercased())
    }
}

// MARK: - SSH config

public struct SSHHost: Hashable, Identifiable {
    public var id: String { alias }
    public let alias: String
    public var hostName: String?
    public var user: String?
    public var port: Int?

    public init(alias: String, hostName: String? = nil, user: String? = nil, port: Int? = nil) {
        self.alias = alias
        self.hostName = hostName
        self.user = user
        self.port = port
    }

    public var detail: String {
        var s = ""
        if let user { s += user + "@" }
        s += hostName ?? alias
        if let port, port != 22 { s += ":\(port)" }
        return s
    }
}

public enum SSHConfigParser {
    /// Parses `Host` blocks. Wildcard/negated patterns are skipped because they are
    /// not connectable targets. `Include` directives are resolved through `include`.
    public static func parse(_ text: String, include: ((String) -> [String])? = nil, depth: Int = 0) -> [SSHHost] {
        var hosts: [SSHHost] = []
        var current: [Int] = [] // indexes into hosts for the active Host line
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let (key, value) = splitKeyValue(line)
            switch key.lowercased() {
            case "host":
                current = []
                for alias in value.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) {
                    let unquoted = alias.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    if unquoted.contains("*") || unquoted.contains("?") || unquoted.hasPrefix("!") { continue }
                    if hosts.contains(where: { $0.alias == unquoted }) { continue }
                    hosts.append(SSHHost(alias: unquoted))
                    current.append(hosts.count - 1)
                }
            case "match":
                current = []
            case "hostname":
                for i in current where hosts[i].hostName == nil { hosts[i].hostName = value }
            case "user":
                for i in current where hosts[i].user == nil { hosts[i].user = value }
            case "port":
                for i in current where hosts[i].port == nil { hosts[i].port = Int(value) }
            case "include":
                guard depth < 4, let include else { continue }
                for pattern in value.split(separator: " ").map(String.init) {
                    for contents in include(pattern) {
                        for host in parse(contents, include: include, depth: depth + 1)
                        where !hosts.contains(where: { $0.alias == host.alias }) {
                            hosts.append(host)
                        }
                    }
                }
            default:
                continue
            }
        }
        return hosts
    }

    static func splitKeyValue(_ line: String) -> (String, String) {
        // ssh_config allows "Key Value" and "Key=Value".
        if let eq = line.firstIndex(of: "="), !line[..<eq].contains(" ") {
            return (String(line[..<eq]).trimmingCharacters(in: .whitespaces),
                    String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
        }
        let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count == 2 else { return (line, "") }
        var value = String(parts[1]).trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("=") { value = String(value.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return (String(parts[0]), value)
    }
}
