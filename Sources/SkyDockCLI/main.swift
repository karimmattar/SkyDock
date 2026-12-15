import Foundation
import SkyDockKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// skydock — command-line companion for SkyDock.
// Talks to the running app over a user-only Unix socket. Never blocks for long and never
// prints anything when a shell hook calls it (`command-finished`), so it is safe there.

let usage = """
skydock \(SkyDockInfo.version) — control SkyDock from your terminal

USAGE
  skydock notify <title> [--body TEXT] [--icon SF_SYMBOL] [--style info|success|warning|error]
                         [--duration SECONDS] [--url https://…] [--sound]
  skydock run [--name NAME] -- <command> [args…]   Show a live activity while a command runs
  skydock progress <id> <0-100> [--title TEXT] [--subtitle TEXT]
  skydock done <id> [--failed] [--message TEXT]
  skydock timer <duration> [label]                  e.g. skydock timer 25m "Deep work"
  skydock timer stop
  skydock pomodoro
  skydock awake [on|off|toggle|<duration>]          Keep the Mac awake (e.g. skydock awake 2h)
  skydock open [tab]                                home shelf clipboard dev agents timer system actions notes mirror
  skydock toggle | collapse
  skydock bar [query]                               Open the Command Bar (optionally with a search)
  skydock shelf <files…>                            Put files on the notch shelf
  skydock status
  skydock usage [--days N] [--json]                 AI agent tokens, API value and plan limits, from local logs
  skydock shell-init <zsh|bash|fish>                Notify when long commands finish
  skydock uninstall [--erase]                       Open SkyDock's confirmation to uninstall it (or, with
                                                    --erase, to erase its data and start fresh)
  skydock command-finished --status N --seconds S --command CMD   (used by shell-init)
  skydock version

\(hubUsage)
ENVIRONMENT
  SKYDOCK_SOCKET        Override the socket path
  SKYDOCK_MIN_SECONDS   Threshold for shell-init notifications (default 10)
"""

// MARK: - Helpers

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("skydock: " + message + "\n").utf8))
    exit(code)
}

func printOut(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

/// Argument parsing lives in SkyDockKit (`CommandLineArguments`) so it is unit-tested.
typealias Arguments = CommandLineArguments

let socketPath = IPC.socketPath()

@discardableResult
func send(_ command: String, _ params: [String: String] = [:], quiet: Bool = false, timeout: Double = 3) -> IPCResponse? {
    do {
        let response = try UnixSocket.send(IPCRequest(command: command, params: params, version: IPC.protocolVersion), to: socketPath, timeout: timeout)
        if !response.ok && !quiet {
            FileHandle.standardError.write(Data(("skydock: " + (response.message ?? "request failed") + "\n").utf8))
        }
        return response
    } catch let error as UnixSocketError where error.isNotRunning {
        if !quiet { fail("SkyDock is not running. Launch it from /Applications first.", code: 69) }
        return nil
    } catch {
        if !quiet { fail("\(error)") }
        return nil
    }
}

func requireOK(_ response: IPCResponse?) {
    guard let response, response.ok else { exit(1) }
    if let message = response.message, !message.isEmpty { printOut(message) }
}

/// Absolute path of this executable as the user invoked it (keeps symlinks such as
/// ~/.local/bin/skydock stable even if the app is updated in place).
func invokedExecutablePath() -> String {
    let arg0 = CommandLine.arguments[0]
    if arg0.hasPrefix("/") { return arg0 }
    if arg0.contains("/") {
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(arg0).standardized.path
    }
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    for dir in path.split(separator: ":") {
        let candidate = String(dir) + "/" + arg0
        if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    return Bundle.main.executablePath ?? arg0
}

/// Reads piped standard input, up to `limit` bytes (hook payloads include tool inputs, which
/// can be large; anything beyond the limit is not read, so memory stays bounded).
func readStdinIfPiped(limit: Int = 8 * 1_048_576) -> String {
    guard isatty(STDIN_FILENO) == 0 else { return "" }
    var data = Data()
    let input = FileHandle.standardInput
    while data.count < limit {
        let chunk = input.readData(ofLength: min(65_536, limit - data.count))
        if chunk.isEmpty { break }
        data.append(chunk)
    }
    return String(decoding: data, as: UTF8.self)
}

/// Hook mode: whatever happens (a stalled pipe, a slow app), exit 0 after `seconds`. Shells
/// treat a hook's exit code and output as signals, so a hook must never hang or fail.
func exitQuietlyAfter(seconds: UInt32) {
    signal(SIGALRM) { _ in _exit(0) }
    alarm(seconds)
}

func home() -> String {
    // Honor $HOME like other command-line tools do; fall back to the account's home directory.
    if let env = ProcessInfo.processInfo.environment["HOME"], env.hasPrefix("/") { return env }
    return NSHomeDirectory()
}

// MARK: - Commands

func cmdNotify(_ rest: [String]) {
    let a = Arguments(rest, booleanFlags: ["sound"],
                      aliases: ["b": "body", "i": "icon", "s": "style", "d": "duration", "u": "url"])
    guard let title = a.positional.first, !title.isEmpty else { fail("usage: skydock notify <title> [--body TEXT]") }
    var params: [String: String] = ["title": title]
    let body = a.options["body"] ?? (a.positional.count > 1 ? a.positional.dropFirst().joined(separator: " ") : nil)
    if let body { params["body"] = body }
    if let icon = a.options["icon"] { params["icon"] = icon }
    if let style = a.options["style"] { params["style"] = NotifyStyle(loose: style).rawValue }
    if let duration = a.options["duration"] { params["duration"] = duration }
    if let url = a.options["url"] {
        // The app adds an "Open" button for http(s) links only; say so instead of dropping it silently.
        guard let scheme = URL(string: url)?.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            fail("--url must be an http:// or https:// link")
        }
        params["url"] = url
    }
    if a.flags.contains("sound") { params["sound"] = "1" }
    requireOK(send(IPCCommand.notify, params))
}

func cmdRun(_ rest: [String]) -> Never {
    let a = Arguments(rest, aliases: ["n": "name"])
    var command = a.passthrough
    if command.isEmpty { command = a.positional }
    guard !command.isEmpty else { fail("usage: skydock run [--name NAME] -- <command> [args…]") }

    let id = "run-\(getpid())-\(Int(Date().timeIntervalSince1970))"
    let name = a.options["name"] ?? command.joined(separator: " ")
    send(IPCCommand.activityStart, [
        "id": id, "title": Format.summarize(name, limit: 40),
        "subtitle": (FileManager.default.currentDirectoryPath as NSString).lastPathComponent,
        "icon": "terminal",
    ], quiet: true, timeout: 1)

    // Let Ctrl-C reach the child (same process group) while we survive to report it.
    // A caught (not ignored) handler is reset to default in the child on exec.
    signal(SIGINT) { _ in }
    signal(SIGTERM) { _ in }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = command
    let start = Date()
    var exitCode: Int32 = 127
    var cancelled = false
    do {
        try process.run()
        process.waitUntilExit()
        if process.terminationReason == .uncaughtSignal {
            exitCode = 128 + process.terminationStatus
            cancelled = process.terminationStatus == SIGINT || process.terminationStatus == SIGTERM
        } else {
            exitCode = process.terminationStatus
        }
    } catch {
        FileHandle.standardError.write(Data("skydock: could not start \(command[0]): \(error)\n".utf8))
    }
    let elapsed = Date().timeIntervalSince(start)
    let status = cancelled ? "cancelled" : (exitCode == 0 ? "success" : "failure")
    send(IPCCommand.activityEnd, [
        "id": id, "status": status,
        "message": cancelled ? "Cancelled" : (exitCode == 0 ? "Done in \(Format.duration(elapsed))" : "Exit \(exitCode) after \(Format.duration(elapsed))"),
        "title": Format.summarize(name, limit: 40),
    ], quiet: true, timeout: 1)
    exit(exitCode)
}

func cmdProgress(_ rest: [String]) {
    let a = Arguments(rest, aliases: ["t": "title"])
    guard a.positional.count >= 2, let value = Double(a.positional[1]) else {
        fail("usage: skydock progress <id> <0-100> [--title TEXT]")
    }
    var params = ["id": a.positional[0], "progress": String(min(max(value, 0), 100) / 100)]
    if let t = a.options["title"] { params["title"] = t }
    if let s = a.options["subtitle"] { params["subtitle"] = s }
    // Create on first use so scripts don't need a separate "start".
    if let response = send(IPCCommand.activityUpdate, params, quiet: true), response.ok { return }
    requireOK(send(IPCCommand.activityStart, params))
}

func cmdDone(_ rest: [String]) {
    let a = Arguments(rest, booleanFlags: ["failed"], aliases: ["m": "message"])
    guard let id = a.positional.first else { fail("usage: skydock done <id> [--failed] [--message TEXT]") }
    var params = ["id": id, "status": a.flags.contains("failed") ? "failure" : "success"]
    if let m = a.options["message"] { params["message"] = m }
    requireOK(send(IPCCommand.activityEnd, params))
}

func cmdTimer(_ rest: [String]) {
    guard let first = rest.first else { fail("usage: skydock timer <duration> [label] | skydock timer stop") }
    if ["stop", "cancel", "off"].contains(first.lowercased()) {
        requireOK(send(IPCCommand.timerStop))
        return
    }
    guard let seconds = DurationParser.seconds(from: first) else {
        fail("could not understand duration '\(first)'. Try 25m, 1h30m, 90s or 5:00")
    }
    var params = ["seconds": String(Int(seconds))]
    if rest.count > 1 { params["label"] = rest.dropFirst().joined(separator: " ") }
    requireOK(send(IPCCommand.timerStart, params))
}

func cmdAwake(_ rest: [String]) {
    let arg = rest.first?.lowercased() ?? "on"
    switch arg {
    case "on", "off", "toggle":
        requireOK(send(IPCCommand.awake, ["mode": arg]))
    default:
        guard let seconds = DurationParser.seconds(from: arg) else { fail("usage: skydock awake [on|off|toggle|<duration>]") }
        requireOK(send(IPCCommand.awake, ["mode": "on", "minutes": String(Int((seconds / 60).rounded(.up)))]))
    }
}

func cmdOpen(_ rest: [String]) {
    var params: [String: String] = [:]
    if let tab = rest.first {
        guard DockTab.parse(tab) != nil else {
            fail("unknown tab '\(tab)'. Tabs: " + DockTab.allCases.map(\.rawValue).joined(separator: ", "))
        }
        params["tab"] = tab
    }
    requireOK(send(IPCCommand.open, params))
}

func cmdShelf(_ rest: [String]) {
    guard !rest.isEmpty else { fail("usage: skydock shelf <files…>") }
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var paths: [String] = []
    for item in rest {
        let expanded = (item as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : cwd.appendingPathComponent(expanded)
        let path = url.standardized.path
        guard FileManager.default.fileExists(atPath: path) else { fail("no such file: \(item)") }
        paths.append(path)
    }
    requireOK(send(IPCCommand.shelfAdd, ["paths": paths.joined(separator: "\n")]))
}

func cmdStatus() {
    guard let response = send(IPCCommand.status), response.ok else { exit(1) }
    printOut("SkyDock is running")
    for (key, value) in (response.data ?? [:]).sorted(by: { $0.key < $1.key }) {
        printOut("  \(key): \(value)")
    }
}

/// Reads Claude Code's and Codex's local logs directly (the app doesn't need to be running).
func cmdUsage(_ rest: [String]) {
    let a = Arguments(rest, booleanFlags: ["json"], aliases: ["d": "days"])
    let dayCount = min(max(Int(a.options["days"] ?? "7") ?? 7, 1), 90)
    let now = Date()
    let scanner = UsageScanner(lookback: TimeInterval(dayCount + 1) * 86_400)
    let scan = scanner.scan(now: now)
    let report = UsageReport.build(records: scan.records, limits: scan.limits, dayCount: dayCount, now: now)

    if a.flags.contains("json") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(report) else { fail("could not encode the report") }
        printOut(String(decoding: data, as: UTF8.self))
        return
    }
    guard !report.isEmpty else {
        printOut("No Claude Code or Codex usage in the last \(dayCount) day\(dayCount == 1 ? "" : "s").")
        printOut("SkyDock reads ~/.claude/projects and ~/.codex/sessions (or $CLAUDE_CONFIG_DIR and $CODEX_HOME).")
        return
    }

    func pad(_ text: String, _ width: Int, right: Bool = false) -> String {
        let space = String(repeating: " ", count: max(0, width - text.count))
        return right ? space + text : text + space
    }
    func cell(_ totals: UsageTotals) -> String {
        guard totals.responses > 0 else { return pad("—", 18) }
        return pad(pad(Format.tokens(totals.tokens.total), 6, right: true) + "  " + pad(Format.usd(totals.cost), 8, right: true), 18)
    }
    let dayFormat = DateFormatter()
    dayFormat.setLocalizedDateFormatFromTemplate("EEE d MMM")
    let timeFormat = DateFormatter()
    timeFormat.timeStyle = .short
    let weekdayTime = DateFormatter()
    weekdayTime.setLocalizedDateFormatFromTemplate("EEE j:mm")

    printOut("AI agent usage, last \(dayCount) day\(dayCount == 1 ? "" : "s")")
    printOut("Tokens from local logs; $ is the estimated API list-price value, not a bill.\n")
    printOut(pad("", 12) + pad("Claude Code", 20) + pad("Codex", 20) + "Total")
    for day in report.days.reversed() where day.total.responses > 0 || day.start == report.today?.start {
        let label = day.start == report.today?.start ? "Today" : dayFormat.string(from: day.start)
        printOut(pad(label, 12) + cell(day.claude) + "  " + cell(day.codex) + "  " + cell(day.total))
    }
    let period = report.period
    printOut(pad("All", 12) + pad("", 40) + cell(period))
    if period.unpricedTokens > 0 {
        printOut("(\(Format.tokens(period.unpricedTokens)) tokens are from models without a known price and aren't in $.)")
    }

    if !report.models.isEmpty {
        printOut("\nModels")
        for item in report.models {
            printOut("  " + pad(item.name, 30) + cell(item.totals))
        }
    }
    if !report.projects.isEmpty {
        printOut("\nProjects")
        for item in report.projects {
            printOut("  " + pad(item.name, 30) + cell(item.totals))
        }
    }

    var limitLines: [String] = []
    if let window = report.claudeWindow {
        limitLines.append("  Claude Code  5-hour window since \(timeFormat.string(from: window.start)), resets \(timeFormat.string(from: window.end))"
                          + " · \(Format.tokens(window.totals.tokens.total)) tokens · \(Format.usd(window.totals.cost)) (estimated from the log)")
    }
    if let limits = report.codexLimits {
        for window in limits.current(now: now) {
            var line = "  Codex        \(window.title): \(Int(window.usedPercent.rounded()))% used"
            if let resets = window.resetsAt {
                line += ", resets " + (Calendar.current.isDate(resets, inSameDayAs: now) ? timeFormat : weekdayTime).string(from: resets)
            }
            limitLines.append(line)
        }
    }
    if !limitLines.isEmpty {
        printOut("\nLimits")
        limitLines.forEach(printOut)
    }
}

/// Hooks from SkyDock 2.0 and earlier run `skydock agent-hook <agent>`. The app removes them
/// when it starts; until it has, they get a quiet success so the agent carries on. A Codex
/// `notify` program SkyDock was passing events on to (`--then`) still gets every event.
func cmdLegacyAgentHook(_ rest: [String]) -> Never {
    if let flag = rest.firstIndex(of: LegacyAgentHooks.chainFlag) {
        spawnDetached(Array(rest[(flag + 1)...]))
    }
    exit(0)
}

/// Starts `argv` (looked up on PATH like Codex does) without waiting for it.
func spawnDetached(_ argv: [String]) {
    guard let program = argv.first, !program.isEmpty else { return }
    var cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    defer { cArgs.forEach { free($0) } }
    var pid = pid_t()
    _ = posix_spawnp(&pid, program, nil, nil, &cArgs, environ)
}

func cmdCommandFinished(_ rest: [String]) -> Never {
    exitQuietlyAfter(seconds: 2)
    let a = Arguments(rest)
    var params: [String: String] = [:]
    params["status"] = a.options["status"] ?? "0"
    params["seconds"] = a.options["seconds"] ?? "0"
    params["command"] = Format.summarize(a.options["command"] ?? "Command", limit: 60)
    if let pwd = a.options["pwd"] { params["cwd"] = pwd }
    if let term = ProcessInfo.processInfo.environment["TERM_PROGRAM"] { params["term"] = term }
    if let bundle = ProcessInfo.processInfo.environment["__CFBundleIdentifier"] { params["termBundle"] = bundle }
    send(IPCCommand.commandFinished, params, quiet: true, timeout: 1)
    exit(0)
}

func cmdShellInit(_ rest: [String]) {
    let shellName = rest.first ?? (ProcessInfo.processInfo.environment["SHELL"].map { ($0 as NSString).lastPathComponent } ?? "zsh")
    guard let shell = ShellIntegration.Shell(rawValue: shellName) else { fail("supported shells: zsh, bash, fish") }
    printOut(ShellIntegration.script(for: shell, cliPath: invokedExecutablePath()))
}

/// `path` with the home folder written as `~`, for messages.
func tilde(_ path: String) -> String {
    let home = home()
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

// MARK: uninstall

/// Asks the app to show its uninstall (or erase) confirmation, launching it first if needed.
/// Nothing is removed until the person confirms in the app.
func cmdUninstall(_ rest: [String]) {
    let a = Arguments(rest, booleanFlags: ["erase"])
    let params = ["mode": a.flags.contains("erase") ? "erase" : "uninstall"]
    func isRunning() -> Bool {
        (try? UnixSocket.send(IPCRequest(command: IPCCommand.ping), to: socketPath, timeout: 0.5))?.ok == true
    }
    if !isRunning() {
        #if canImport(Darwin)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-b", SkyDockInfo.bundleIdentifier]
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try? open.run()
        open.waitUntilExit()
        let deadline = Date().addingTimeInterval(10)
        while !isRunning() && Date() < deadline { usleep(200_000) }
        #endif
        guard isRunning() else {
            fail("SkyDock isn't running and couldn't be opened. To remove what it left behind, see " +
                 SkyDockInfo.repositoryURL + "#uninstalling", code: 69)
        }
    }
    requireOK(send(IPCCommand.uninstall, params))
}

// MARK: - Dispatch

var args = Array(CommandLine.arguments.dropFirst())
guard let subcommand = args.first else {
    printOut(usage)
    exit(0)
}
let rest = Array(args.dropFirst())

switch subcommand {
case "notify", "n": cmdNotify(rest)
case "run": cmdRun(rest)
case "progress": cmdProgress(rest)
case "done", "finish": cmdDone(rest)
case "timer", "t": cmdTimer(rest)
case "pomodoro": requireOK(send(IPCCommand.timerStart, ["mode": "pomodoro"]))
case "awake", "caffeinate": cmdAwake(rest)
case "open", "show": cmdOpen(rest)
case "toggle": requireOK(send(IPCCommand.toggle))
case "collapse", "hide": requireOK(send(IPCCommand.collapse))
case "bar", "commandbar", "launcher":
    requireOK(send(IPCCommand.commandBar, rest.isEmpty ? [:] : ["query": rest.joined(separator: " ")]))
case "shelf", "drop": cmdShelf(rest)
case "status": cmdStatus()
case "usage", "tokens", "cost": cmdUsage(rest)
case "ping": requireOK(send(IPCCommand.ping))
case "agent-hook": cmdLegacyAgentHook(rest)
case "command-finished": cmdCommandFinished(rest)
case "shell-init": cmdShellInit(rest)
case "uninstall": cmdUninstall(rest)
case "chat", "chats": cmdChat(rest)
case "approvals", "permissions": cmdApprovals()
case "approve", "allow": cmdDecide(rest, decision: .allowOnce)
case "deny", "reject": cmdDecide(rest, decision: .deny)
case "automation", "automations", "auto": cmdAutomation(rest)
case "providers", "provider", "agents": cmdProviders(rest)
case "mcp": cmdMCP(rest)
case "daemon", "service": cmdDaemon(rest)
case "version", "--version", "-v": printOut("skydock \(SkyDockInfo.version)")
case "help", "--help", "-h": printOut(usage)
default:
    fail("unknown command '\(subcommand)'. Run 'skydock help'.", code: 64)
}
