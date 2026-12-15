import Foundation
import SkyDockDaemonCore
import SkyDockKit

// skydockd — SkyDock's agent service.
//
//   skydockd [run]       Run the service (launchd starts it this way).
//   skydockd mcp-stdio   SkyDock's MCP tools over stdio, relayed to the running service.
//   skydockd mock-agent  A test ACP agent (see MockAgent).
//   skydockd version     Print the version.

signal(SIGPIPE, SIG_IGN)

/// Signal sources must outlive the switch below.
var retainedSignalSources: [DispatchSourceSignal] = []

/// This program's absolute path, for agents that start `skydockd mcp-stdio`.
func executablePath() -> String {
    if let path = Bundle.main.executablePath, path.hasPrefix("/") { return path }
    let argument = CommandLine.arguments.first ?? "skydockd"
    if argument.hasPrefix("/") { return argument }
    return FileManager.default.currentDirectoryPath + "/" + argument
}

/// Without a terminal (launchd, `skydock daemon start`), messages go to
/// ~/.skydock/logs/skydockd.log, kept under 2 MB with one older copy.
func redirectLogIfDetached() {
    guard isatty(2) == 0 else { return }
    let folder = SkyDockHome.logsDirectory()
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    let path = folder + "/skydockd.log"
    if let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue, size > 2_000_000 {
        try? FileManager.default.removeItem(atPath: path + ".1")
        try? FileManager.default.moveItem(atPath: path, toPath: path + ".1")
    }
    let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return }
    dup2(fd, 1)
    dup2(fd, 2)
    close(fd)
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first ?? "run" {
case "run":
    redirectLogIfDetached()
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("\(stamp) skydockd \(SkyDockInfo.version) starting (pid \(getpid()))\n".utf8))
    let options = Daemon.Options(bridgeCommand: [executablePath(), "mcp-stdio"],
                                 adapterManifests: Daemon.adapterManifests(near: executablePath()))
    let daemon: Daemon
    do {
        daemon = try Daemon(options: options)
        try daemon.start()
    } catch Daemon.StartError.alreadyRunning {
        // launchd started a second copy, or the app did: nothing to do.
        FileHandle.standardError.write(Data("skydockd: already running\n".utf8))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("skydockd: \(error)\n".utf8))
        exit(1)
    }
    daemon.onExit = { code in exit(code) }
    for signalNumber in [SIGTERM, SIGINT] {
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
        source.setEventHandler {
            daemon.stop()
            exit(0)
        }
        source.resume()
        retainedSignalSources.append(source)
    }
    FileHandle.standardError.write(Data("skydockd \(SkyDockInfo.version) listening on \(daemon.socketPath)\n".utf8))
    dispatchMain()

case "mcp-stdio":
    let token = ProcessInfo.processInfo.environment["SKYDOCK_MCP_TOKEN"]
    exit(MCPStdioBridge.run(token: token))

case "mock-agent":
    let agent = MockAgent()
    agent.start { exit(0) }
    dispatchMain()

case "version", "--version", "-v":
    print("skydockd \(SkyDockInfo.version) (\(SkyDockInfo.build))")

case "help", "--help", "-h":
    print("""
    skydockd — SkyDock's agent service

      skydockd [run]       Run the service (SkyDock starts it for you)
      skydockd mcp-stdio   SkyDock's MCP tools over stdio
      skydockd mock-agent  A test agent that speaks ACP
      skydockd version     Print the version
    """)

default:
    FileHandle.standardError.write(Data("skydockd: unknown command \(arguments[0]). Try skydockd help.\n".utf8))
    exit(64)
}
