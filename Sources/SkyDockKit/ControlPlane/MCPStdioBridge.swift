import Dispatch
import Foundation

/// Serves SkyDock's MCP tools over stdio by relaying each message to the daemon (`mcp.handle`).
/// Agents that can't reach the HTTP endpoint start it as `skydockd mcp-stdio` (with the chat's
/// token in `SKYDOCK_MCP_TOKEN`); other apps can use `skydock mcp`.
///
/// Messages are relayed concurrently, so a slow tool call (a dispatched task that waits for its
/// answer) doesn't hold up pings or other calls; replies are written whole, one per line.
public enum MCPStdioBridge {
    /// Runs until stdin closes. Returns the exit status.
    public static func run(token: String?, socketPath: String = SkyDockHome.socketPath(),
                           input: FileHandle = .standardInput, output: FileHandle = .standardOutput) -> Int32 {
        let connection: DaemonConnection
        do {
            connection = try DaemonConnection.connect(path: socketPath, label: "mcp-stdio")
            connection.start()
        } catch {
            FileHandle.standardError.write(Data("skydock mcp: \(error)\n".utf8))
            return 1
        }
        defer { connection.close() }
        let writeLock = NSLock()
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "app.skydock.mcp-stdio", attributes: .concurrent)

        @Sendable func write(_ value: JSONValue) {
            writeLock.lock()
            defer { writeLock.unlock() }
            output.write(Data((value.compactText + "\n").utf8))
        }

        var buffer = Data()
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[(newline + 1)...])
                let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                guard let message = try? JSONParser.parse(text) else {
                    write(JSONRPCMessage.errorResponse(id: nil, error: JSONRPCError(code: JSONRPCError.parseErrorCode,
                                                                                     message: "Invalid JSON")).json)
                    continue
                }
                group.enter()
                queue.async {
                    defer { group.leave() }
                    let id = JSONRPCMessage.parse(message)?.id
                    var params: JSONValue = ["message": message]
                    if let token, !token.isEmpty { params = params.setting("token", to: .string(token)) }
                    do {
                        let reply = try connection.call(DaemonMethod.mcpHandle, params, timeout: 900)
                        if !reply.isNull { write(reply) }
                    } catch {
                        // Notifications get no answer, even when relaying them failed.
                        if let id {
                            write(JSONRPCMessage.errorResponse(id: id, error: JSONRPCError(
                                code: JSONRPCError.internalErrorCode, message: "SkyDock: \(error)")).json)
                        }
                    }
                }
            }
        }
        group.wait()
        return 0
    }
}
