import Foundation
import SkyDockKit

/// The MCP servers of chats with a model through the gateway. Agents run their own servers;
/// these chats have no agent, so SkyDock starts the servers of the chat's profile itself,
/// on the chat's first turn, and keeps them while the chat is in use.
final class ChatToolService: @unchecked Sendable {
    /// Chats whose servers stay open; the least recently used close first.
    static let openLimit = 4
    /// The variables a server's program gets from SkyDock's own environment (as MCP's own SDKs
    /// do), so no provider key or token reaches it unless the server's settings name it.
    static let inheritedVariables = ["HOME", "LOGNAME", "PATH", "SHELL", "TERM", "USER", "LANG", "TMPDIR"]

    /// The servers of a chat's profile, with programs and secrets resolved. Set by the daemon.
    var resolve: (ChatSession) async -> [ACP.ResolvedMCPServer] = { _ in [] }
    let transport: GatewayTransport
    let environment: () -> [String: String]
    let home: String

    /// The servers open for one chat and the tools they offer.
    final class Toolbox: @unchecked Sendable {
        let signature: String
        let clients: [String: MCPClient]
        let tools: [GatewayChatTools.Tool]
        /// Servers that didn't start, and tools left out, in words.
        let problems: [String]

        init(signature: String, clients: [String: MCPClient], tools: [GatewayChatTools.Tool], problems: [String]) {
            self.signature = signature
            self.clients = clients
            self.tools = tools
            self.problems = problems
        }

        func tool(named name: String) -> GatewayChatTools.Tool? { tools.first { $0.name == name } }

        func close() { clients.values.forEach { $0.close() } }
    }

    private let lock = NSLock()
    private var open: [String: Toolbox] = [:]
    private var recent: [String] = []

    init(transport: GatewayTransport, home: String, environment: @escaping () -> [String: String]) {
        self.transport = transport
        self.home = home
        self.environment = environment
    }

    /// The chat's tools, starting its servers when they aren't open (or its profile changed).
    /// Nil when the chat uses no tools. `fresh` is true when the servers were just started.
    func toolbox(for chat: ChatSession) async -> (box: Toolbox, fresh: Bool)? {
        guard chat.mcpProfileID != nil else { return nil }
        let servers = await resolve(chat)
        guard !servers.isEmpty else {
            close(chatID: chat.id)
            return nil
        }
        let signature = Self.signature(servers)
        if let existing = lock.locked({ open[chat.id] }), existing.signature == signature {
            touch(chat.id)
            return (existing, false)
        }
        close(chatID: chat.id)

        var clients: [String: MCPClient] = [:]
        var listed: [String: [MCPToolInfo]] = [:]
        var problems: [String] = []
        await withTaskGroup(of: (String, Result<(MCPClient, [MCPToolInfo]), Error>).self) { group in
            for server in servers {
                group.addTask {
                    do {
                        return (server.name, .success(try await self.connect(server)))
                    } catch {
                        return (server.name, .failure(error))
                    }
                }
            }
            for await (name, outcome) in group {
                switch outcome {
                case let .success((client, tools)):
                    clients[name] = client
                    listed[name] = tools
                case let .failure(error):
                    problems.append("The MCP server “\(name)” didn't start, so its tools were left out: \(Self.describe(error))")
                }
            }
        }
        // Profile order, so the model sees the same tools in the same order each time.
        let (tools, leftOut) = GatewayChatTools.tools(from: servers.compactMap { server in
            listed[server.name].map { (name: server.name, tools: $0) }
        })
        if leftOut > 0 {
            problems.append("\(leftOut) tools were left out: a model gets at most \(GatewayChatTools.maxTools).")
        }
        let box = Toolbox(signature: signature, clients: clients, tools: tools, problems: problems.sorted())
        var evicted: [Toolbox] = []
        lock.locked {
            open[chat.id] = box
            recent.removeAll { $0 == chat.id }
            recent.append(chat.id)
            while recent.count > Self.openLimit {
                let oldest = recent.removeFirst()
                if let old = open.removeValue(forKey: oldest) { evicted.append(old) }
            }
        }
        evicted.forEach { $0.close() }
        return (box, true)
    }

    private func touch(_ chatID: String) {
        lock.locked {
            recent.removeAll { $0 == chatID }
            recent.append(chatID)
        }
    }

    func close(chatID: String) {
        let box = lock.locked { () -> Toolbox? in
            recent.removeAll { $0 == chatID }
            return open.removeValue(forKey: chatID)
        }
        box?.close()
    }

    func closeAll() {
        let boxes = lock.locked { () -> [Toolbox] in
            defer {
                open = [:]
                recent = []
            }
            return Array(open.values)
        }
        boxes.forEach { $0.close() }
    }

    var openChats: [String] { lock.locked { recent } }

    /// What identifies a set of servers, so a changed profile, server or secret reopens them.
    /// It holds secret values, so it stays in memory: never saved, logged or sent.
    static func signature(_ servers: [ACP.ResolvedMCPServer]) -> String {
        servers.map { server -> String in
            switch server {
            case let .stdio(name, command, args, env):
                return "stdio|\(name)|\(command)|\(args.joined(separator: "\u{1F}"))|\(env.map { "\($0.0)=\($0.1)" }.joined(separator: "\u{1F}"))"
            case let .http(name, url, headers):
                return "http|\(name)|\(url)|\(headers.map { "\($0.0)=\($0.1)" }.joined(separator: "\u{1F}"))"
            }
        }.joined(separator: "\n")
    }

    /// Why a server that quit without saying anything left no tools.
    static func quitMessage(_ status: Int32) -> String {
        "it quit before answering (exit status \(status)). The command must start an MCP server, "
            + "for example: npx -y @modelcontextprotocol/server-filesystem ~/Projects"
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? JSONRPCError { return error.message }
        if let error = error as? AgentProcess.SpawnError { return error.message }
        if error is GatewayTimeout { return "it didn't answer in time." }
        return error.localizedDescription
    }

    private func connect(_ server: ACP.ResolvedMCPServer) async throws -> (MCPClient, [MCPToolInfo]) {
        let client: MCPClient
        var process: AgentProcess?
        switch server {
        case let .stdio(name, command, args, env):
            let inherited = environment()
            var variables: [String: String] = [:]
            for key in Self.inheritedVariables { if let value = inherited[key] { variables[key] = value } }
            for (key, value) in env { variables[key] = value }
            let started = try AgentProcess.spawn([command] + args, environment: variables, cwd: home)
            process = started
            let peer = JSONRPCPeer(readFD: started.stdoutFD, writeFD: started.stdinFD, label: "mcp-\(name)-\(started.pid)")
            let channel = MCPPeerChannel(peer: peer) { started.terminate(grace: 2) }
            started.onExit { [weak peer] _ in peer?.close() }
            client = MCPClient(name: name, channel: channel)
        case let .http(name, url, headers):
            guard let address = URL(string: url) else { throw JSONRPCError(code: JSONRPCError.invalidParamsCode, message: "its address isn't valid.") }
            client = MCPClient(name: name, channel: MCPHTTPChannel(url: address, headers: headers, transport: transport))
        }
        do {
            try await client.connect()
            return (client, try await client.tools())
        } catch {
            client.close()
            if let process {
                // Say why the program stopped, when it said so.
                try? await Task.sleep(nanoseconds: 200_000_000)
                let tail = process.stderrTail.split(separator: "\n").suffix(2).joined(separator: " ")
                    .trimmingCharacters(in: .whitespaces)
                if !tail.isEmpty { throw JSONRPCError(code: JSONRPCError.internalErrorCode, message: Format.summarize(tail, limit: 240)) }
                // It quit without a word: most likely the command isn't an MCP server at all
                // (a shell command such as pwd prints its answer and exits).
                if let status = process.exitedStatus {
                    throw JSONRPCError(code: JSONRPCError.internalErrorCode, message: Self.quitMessage(status))
                }
            }
            throw error
        }
    }
}
