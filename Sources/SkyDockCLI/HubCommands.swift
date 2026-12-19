import Foundation
import SkyDockKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// Commands for SkyDock's agent hub, which talk to the agent service (`skydockd`) over
// ~/.skydock/daemon.sock: chats with Claude, GPT, Gemini and Antigravity, approvals, automations, MCP.

let hubUsage = """
AGENT HUB (Claude, GPT, Gemini and Antigravity through SkyDock's agent service)
  skydock chat new <claude|gpt|gemini|antigravity> [prompt…] [--folder PATH] [--mode MODE] [--model MODEL]
                   [--title TEXT] [--attach FILE]… [--wait]
  skydock chat new gateway [prompt…] [--model skydock/auto|PROVIDER/MODEL] [--profile MCP_PROFILE_ID]
                   (no folder, through the LLM gateway; a profile's tools ask before each call)
  skydock chat send <chat> <prompt…> [--attach FILE]… [--wait]
  skydock chat list [--provider P] [--query TEXT] [--all] [--json]
  skydock chat show <chat> [--limit N] [--json]
  skydock chat wait <chat> [--timeout SECONDS]
  skydock chat cancel|fork|resume|archive|unarchive|delete <chat>
  skydock chat mode <chat> <mode>
  skydock chat model <chat> [model]                 Switch models, or list the ones the agent offers
  skydock approvals                                 Pending permission requests
  skydock approve <request> [--session] | skydock deny <request>
  skydock automation list [--json] | run <automation> [--input TEXT] | runs [automation] | cancel <run>
  skydock automation add <file.json|-> | delete <automation> | discard <run>   (discard: a run's worktree)
  skydock providers [--check] [--json]              Which agents are installed and signed in
  skydock providers install [provider|all] [--force]   Install or update the agents SkyDock looks after
  skydock providers auto-install on|off             Let SkyDock install and update them by itself
  skydock providers key <provider> [--clear]        Save an API key in the Keychain (asked for, not echoed)
  skydock providers model <provider> [model] [--clear]   The model new chats start with
  skydock mcp                                       SkyDock's MCP tools over stdio, for other apps
  skydock mcp endpoint [--rotate] [--json]          The local HTTP endpoint and its token
  skydock daemon status|start|stop|restart

  <chat> is a chat id or the start of one (8 characters are plenty).
"""

// MARK: - Connection

func hubCall(_ method: String, _ params: JSONValue = [:], timeout: TimeInterval = 30) -> JSONValue {
    do {
        return try DaemonConnection.oneShot(method, params, timeout: timeout)
    } catch let error as DaemonConnectionError {
        fail(error.description, code: 69)
    } catch let error as JSONRPCError {
        fail(error.message)
    } catch {
        fail("\(error)")
    }
}

func printJSON(_ value: JSONValue) {
    printOut(JSONFormatter.string(from: value, style: .pretty(indent: 2)))
}

/// Accepts a full chat id or a unique prefix of one.
func resolveChat(_ reference: String) -> String {
    if reference.count >= 32 { return reference }
    let chats = hubCall(DaemonMethod.sessionsList, ["includeArchived": true, "limit": 1000])["sessions"]?.arrayValue ?? []
    let matches = chats.compactMap { $0["id"]?.stringValue }.filter { $0.hasPrefix(reference.lowercased()) }
    guard matches.count == 1 else {
        fail(matches.isEmpty ? "no chat starts with \(reference)" : "\(reference) matches \(matches.count) chats; type more of the id")
    }
    return matches[0]
}

func attachments(_ args: [String]) -> [JSONValue] {
    // --attach may repeat: collect every value after it.
    var paths: [String] = []
    var index = 0
    while index < args.count {
        if args[index] == "--attach" || args[index] == "-a", index + 1 < args.count {
            let path = (args[index + 1] as NSString).expandingTildeInPath
            let absolute = path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
            guard FileManager.default.fileExists(atPath: absolute) else { fail("\(args[index + 1]) doesn't exist") }
            paths.append(absolute)
            index += 2
        } else {
            index += 1
        }
    }
    return paths.map { .string($0) }
}

/// Arguments without the `--attach` pairs (so they don't become prompt words).
func withoutAttachments(_ args: [String]) -> [String] {
    var out: [String] = []
    var index = 0
    while index < args.count {
        if args[index] == "--attach" || args[index] == "-a" { index += 2 } else { out.append(args[index]); index += 1 }
    }
    return out
}

func shortID(_ id: String) -> String { String(id.prefix(8)) }

func relativeTime(_ seconds: Double?) -> String {
    guard let seconds else { return "" }
    let delta = Date().timeIntervalSince1970 - seconds
    if delta < 60 { return "just now" }
    if delta < 3600 { return "\(Int(delta / 60))m ago" }
    if delta < 86_400 { return "\(Int(delta / 3600))h ago" }
    return "\(Int(delta / 86_400))d ago"
}

/// Waits for the chat's turn and prints its answer; exits 1 when it failed.
func waitAndPrint(_ id: String, timeout: Int = 3600) -> Never {
    let result = hubCall(DaemonMethod.sessionsWait, ["id": .string(id), "timeout": JSONValue(timeout)],
                         timeout: TimeInterval(timeout + 30))
    guard result["finished"]?.boolValue == true else { fail("still working after \(timeout) seconds (chat \(shortID(id)))", code: 75) }
    if let answer = result["answer"]?.stringValue { printOut(answer) }
    if let error = result["error"]?.stringValue { fail(error) }
    if result["stopReason"]?.stringValue == "cancelled" { fail("stopped", code: 130) }
    exit(0)
}

// MARK: - chat

func cmdChat(_ rest: [String]) {
    guard let action = rest.first else { printOut(hubUsage); return }
    let raw = Array(rest.dropFirst())
    let files = attachments(raw)
    let a = Arguments(withoutAttachments(raw), booleanFlags: ["wait", "json", "all", "preview"])

    switch action {
    case "handoff", "hand-off":
        cmdHandoff(a)

    case "new", "start":
        if let first = a.positional.first?.lowercased(), first == "gateway" || first == "llm" {
            // A chat with a model through the LLM gateway: no folder or agent; tools only from --profile.
            var prompt = a.positional.dropFirst().joined(separator: " ")
            if prompt.isEmpty { prompt = readStdinIfPiped() }
            let params = JSONValue.object(dropNils: [
                ("transport", "llm"), ("prompt", .string(prompt)), ("attachments", .array(files)), ("origin", "cli"),
                ("title", a.options["title"].map(JSONValue.string)), ("model", a.options["model"].map(JSONValue.string)),
                ("mcpProfileId", a.options["profile"].map(JSONValue.string)),
            ])
            let session = hubCall(DaemonMethod.sessionsCreate, params)["session"] ?? [:]
            let id = session["id"]?.stringValue ?? ""
            if a.flags.contains("wait"), !prompt.isEmpty || !files.isEmpty { waitAndPrint(id) }
            if a.flags.contains("json") { printJSON(session) } else {
                printOut("\(id)  \(GatewayChat.label(forModel: session["model"]?.stringValue)) through the gateway"
                         + (prompt.isEmpty ? "" : " — working"))
            }
            return
        }
        guard let providerName = a.positional.first, let provider = AgentProvider(loose: providerName) else {
            fail("usage: skydock chat new <claude|gpt|gemini|antigravity|gateway> [prompt…]", code: 64)
        }
        var prompt = a.positional.dropFirst().joined(separator: " ")
        if prompt.isEmpty { prompt = readStdinIfPiped() }
        let folder = (a.options["folder"].map { ($0 as NSString).expandingTildeInPath }) ?? FileManager.default.currentDirectoryPath
        let absolute = folder.hasPrefix("/") ? folder : FileManager.default.currentDirectoryPath + "/" + folder
        let params = JSONValue.object(dropNils: [
            ("provider", .string(provider.rawValue)), ("workspacePath", .string(absolute)), ("prompt", .string(prompt)),
            ("attachments", .array(files)), ("origin", "cli"),
            ("permissionMode", a.options["mode"].map(JSONValue.string)), ("title", a.options["title"].map(JSONValue.string)),
            ("model", a.options["model"].map(JSONValue.string)),
            ("mcpProfileId", a.options["profile"].map(JSONValue.string)),
        ])
        let session = hubCall(DaemonMethod.sessionsCreate, params)["session"] ?? [:]
        let id = session["id"]?.stringValue ?? ""
        if a.flags.contains("wait"), !prompt.isEmpty || !files.isEmpty { waitAndPrint(id) }
        if a.flags.contains("json") { printJSON(session) } else {
            printOut("\(id)  \(provider.displayName) in \(tilde(absolute))\(prompt.isEmpty ? "" : " — working")")
        }

    case "send", "prompt":
        guard let reference = a.positional.first else { fail("usage: skydock chat send <chat> <prompt…>", code: 64) }
        let id = resolveChat(reference)
        var prompt = a.positional.dropFirst().joined(separator: " ")
        if prompt.isEmpty { prompt = readStdinIfPiped() }
        _ = hubCall(DaemonMethod.sessionsPrompt, ["id": .string(id), "text": .string(prompt), "attachments": .array(files)])
        if a.flags.contains("wait") { waitAndPrint(id) }
        printOut("sent to \(shortID(id))")

    case "list", "ls":
        let params = JSONValue.object(dropNils: [
            ("includeArchived", .bool(a.flags.contains("all"))), ("query", a.options["query"].map(JSONValue.string)),
            ("provider", a.options["provider"].map(JSONValue.string)),
        ])
        let sessions = hubCall(DaemonMethod.sessionsList, params)["sessions"]?.arrayValue ?? []
        if a.flags.contains("json") { printJSON(.array(sessions)); return }
        if sessions.isEmpty { printOut("No chats yet. Start one with: skydock chat new claude \"…\""); return }
        for s in sessions {
            let provider = s["transport"]?.stringValue == "llm" ? GatewayChat.label(forModel: s["model"]?.stringValue)
                : AgentProvider(rawValue: s["provider"]?.stringValue ?? "")?.displayName ?? "?"
            let status = s["status"]?.stringValue ?? ""
            let marker = status == "running" ? "●" : status == "awaiting_approval" ? "◐" : status == "error" ? "✕" : " "
            let folder = s["workspacePath"]?.stringValue ?? ""
            let project = folder.isEmpty ? ChatSession.noFolder : (folder as NSString).lastPathComponent
            printOut("\(marker) \(shortID(s["id"]?.stringValue ?? ""))  \(provider.padding(toLength: 6, withPad: " ", startingAt: 0)) "
                + "\(project.padding(toLength: 16, withPad: " ", startingAt: 0)) \(s["title"]?.stringValue ?? "")  "
                + relativeTime(s["updatedAt"]?.doubleValue))
        }

    case "show", "log":
        guard let reference = a.positional.first else { fail("usage: skydock chat show <chat>", code: 64) }
        let id = resolveChat(reference)
        let limit = Int(a.options["limit"] ?? "") ?? 200
        let result = hubCall(DaemonMethod.sessionsEvents, ["id": .string(id), "tail": true, "limit": JSONValue(limit)])
        if a.flags.contains("json") { printJSON(result); return }
        for event in result["events"]?.arrayValue ?? [] {
            let payload = event["payload"] ?? [:]
            switch event["kind"]?.stringValue {
            case "user_prompt": printOut("\n› " + (payload["text"]?.stringValue ?? ""))
            case "text_chunk": printOut(payload["text"]?.stringValue ?? "")
            case "tool_call": printOut("  ⚙ " + (payload["title"]?.stringValue ?? "tool"))
            case "tool_result":
                // A step the person denied, or one that went wrong, gets a cross rather than a tick.
                let failed = ["failed", "cancelled", "canceled"].contains(payload["status"]?.stringValue ?? "")
                printOut((failed ? "  ✕ " : "  ✓ ") + (payload["title"]?.stringValue ?? payload["status"]?.stringValue ?? "done"))
            case "permission_req": printOut("  ? " + (payload["action"]?.stringValue ?? "permission"))
            case "permission_res": printOut("  → " + (payload["decision"]?.stringValue ?? ""))
            case "error": printOut("  ✕ " + (payload["message"]?.stringValue ?? ""))
            case "info": printOut("  · " + (payload["message"]?.stringValue ?? ""))
            default: break
            }
        }
        let live = result[path: "live", "text"]?.stringValue ?? ""
        if !live.isEmpty { printOut(live + " …") }

    case "wait":
        guard let reference = a.positional.first else { fail("usage: skydock chat wait <chat>", code: 64) }
        waitAndPrint(resolveChat(reference), timeout: Int(a.options["timeout"] ?? "") ?? 3600)

    case "cancel", "stop":
        guard let reference = a.positional.first else { fail("usage: skydock chat cancel <chat>", code: 64) }
        let id = resolveChat(reference)
        _ = hubCall(DaemonMethod.sessionsCancel, ["id": .string(id)])
        printOut("stopped \(shortID(id))")

    case "delete", "rm":
        guard let reference = a.positional.first else { fail("usage: skydock chat delete <chat>", code: 64) }
        let id = resolveChat(reference)
        _ = hubCall(DaemonMethod.sessionsDelete, ["id": .string(id)])
        printOut("deleted chat \(shortID(id))")

    case "archive", "unarchive":
        guard let reference = a.positional.first else { fail("usage: skydock chat \(action) <chat>", code: 64) }
        let id = resolveChat(reference)
        _ = hubCall(DaemonMethod.sessionsArchive, ["id": .string(id), "archived": .bool(action == "archive")])
        printOut("\(action)d \(shortID(id))")

    case "fork":
        guard let reference = a.positional.first else { fail("usage: skydock chat fork <chat>", code: 64) }
        let session = hubCall(DaemonMethod.sessionsFork, ["id": .string(resolveChat(reference))], timeout: 120)["session"] ?? [:]
        printOut(session["id"]?.stringValue ?? "")

    case "resume":
        guard let reference = a.positional.first else { fail("usage: skydock chat resume <chat>", code: 64) }
        let id = resolveChat(reference)
        _ = hubCall(DaemonMethod.sessionsResume, ["id": .string(id)], timeout: 120)
        printOut("\(shortID(id)) is connected to its agent again")

    case "mode":
        guard a.positional.count == 2 else { fail("usage: skydock chat mode <chat> <mode>", code: 64) }
        let id = resolveChat(a.positional[0])
        _ = hubCall(DaemonMethod.sessionsSetMode, ["id": .string(id), "mode": .string(a.positional[1])])
        printOut("\(shortID(id)) is now in \(a.positional[1]) mode")

    case "model":
        guard (1...2).contains(a.positional.count) else { fail("usage: skydock chat model <chat> [model]", code: 64) }
        let id = resolveChat(a.positional[0])
        if a.positional.count == 2 {
            _ = hubCall(DaemonMethod.sessionsSetModel, ["id": .string(id), "model": .string(a.positional[1])], timeout: 60)
            printOut("\(shortID(id)) now uses \(a.positional[1])")
            return
        }
        let info = hubCall(DaemonMethod.sessionsGet, ["id": .string(id)])
        let current = info[path: "session", "model"]?.stringValue
        let models = (try? info["models"]?.decode([AgentModelInfo].self)) ?? []
        if a.flags.contains("json") { printJSON(info["models"] ?? []); return }
        printModels(models, current: current, empty: "The agent hasn't listed its models yet. Send a message first, "
                    + "or run: skydock providers --check")

    default:
        fail("unknown chat command '\(action)'. Run 'skydock help'.", code: 64)
    }
}

// MARK: - approvals

func cmdApprovals() {
    let requests = hubCall(DaemonMethod.permissionsPending)["requests"]?.arrayValue ?? []
    if requests.isEmpty { printOut("Nothing is waiting for you."); return }
    for r in requests {
        let provider = AgentProvider(rawValue: r["provider"]?.stringValue ?? "")?.displayName ?? "?"
        // One line per request, so a multi-line command doesn't read as two requests.
        let action = Format.summarize(r["action"]?.stringValue ?? "", limit: 160)
        printOut("\(shortID(r["id"]?.stringValue ?? ""))  \(provider) · \(r["project"]?.stringValue ?? "") · \(action)")
    }
}

func cmdDecide(_ rest: [String], decision: PermissionDecision) {
    let a = Arguments(rest, booleanFlags: ["session"])
    guard let reference = a.positional.first else { fail("usage: skydock approve|deny <request>", code: 64) }
    let requests = hubCall(DaemonMethod.permissionsPending)["requests"]?.arrayValue ?? []
    let ids = requests.compactMap { $0["id"]?.stringValue }.filter { $0.hasPrefix(reference.lowercased()) }
    guard ids.count == 1 else { fail(ids.isEmpty ? "no pending request starts with \(reference)" : "\(reference) is ambiguous") }
    let chosen = decision == .allowOnce && a.flags.contains("session") ? PermissionDecision.allowSession : decision
    let result = hubCall(DaemonMethod.permissionsRespond, ["requestId": .string(ids[0]), "decision": .string(chosen.rawValue)])
    if result["resolved"]?.boolValue != true { fail("that request was already answered") }
}

// MARK: - automations

func cmdAutomation(_ rest: [String]) {
    guard let action = rest.first else { printOut(hubUsage); return }
    let a = Arguments(Array(rest.dropFirst()), booleanFlags: ["json"])
    switch action {
    case "list", "ls":
        let automations = hubCall(DaemonMethod.automationsList)["automations"]?.arrayValue ?? []
        if a.flags.contains("json") { printJSON(.array(automations)); return }
        if automations.isEmpty { printOut("No automations yet."); return }
        for item in automations {
            let enabled = item["enabled"]?.boolValue ?? true
            let last = item[path: "lastRun", "status"]?.stringValue.map { "last: \($0)" } ?? "never run"
            let trigger = item["trigger"]?.stringValue ?? ""
            let schedule = item[path: "triggerConfig", "expression"]?.stringValue.map { " \($0)" } ?? ""
            printOut("\(enabled ? " " : "⏸")\(shortID(item["id"]?.stringValue ?? ""))  \(item["name"]?.stringValue ?? "")  "
                + "(\(trigger)\(schedule), \(last))")
            if let url = item["webhookURL"]?.stringValue { printOut("    webhook: POST \(url)") }
        }
    case "run":
        guard let reference = a.positional.first else { fail("usage: skydock automation run <automation>", code: 64) }
        let params = JSONValue.object(dropNils: [("id", .string(reference)), ("input", a.options["input"].map(JSONValue.string))])
        let run = hubCall(DaemonMethod.automationsRun, params)["run"] ?? [:]
        printOut("started run \(shortID(run["id"]?.stringValue ?? ""))")
    case "runs":
        let params = JSONValue.object(dropNils: [("automationId", a.positional.first.map(JSONValue.string))])
        let runs = hubCall(DaemonMethod.automationsRuns, params)["runs"]?.arrayValue ?? []
        if a.flags.contains("json") { printJSON(.array(runs)); return }
        for run in runs {
            printOut("\(shortID(run["id"]?.stringValue ?? ""))  \(run["status"]?.stringValue ?? "")  \(run["trigger"]?.stringValue ?? "")  "
                + relativeTime(run["startedAt"]?.doubleValue) + (run["worktreePath"]?.stringValue.map { "  worktree: \(tilde($0))" } ?? "")
                + (run["error"]?.stringValue.map { "  — \($0)" } ?? ""))
        }
    case "cancel":
        guard let reference = a.positional.first else { fail("usage: skydock automation cancel <run>", code: 64) }
        let id = runID(matching: reference)
        _ = hubCall(DaemonMethod.automationsCancelRun, ["runId": .string(id)])
        printOut("cancelled run \(shortID(id))")
    case "add", "import":
        guard let source = a.positional.first else { fail("usage: skydock automation add <file.json|->", code: 64) }
        let text = source == "-" ? readStdinIfPiped() : ((try? String(contentsOfFile: source, encoding: .utf8)) ?? "")
        guard let json = try? JSONParser.parse(text) else { fail("\(source) isn't JSON") }
        let saved = hubCall(DaemonMethod.automationsUpsert, ["automation": json])["automation"] ?? [:]
        printOut("saved \(saved["name"]?.stringValue ?? "") (\(saved["id"]?.stringValue ?? ""))")
    case "delete", "rm":
        guard let id = a.positional.first else { fail("usage: skydock automation delete <automation>", code: 64) }
        let deleted = hubCall(DaemonMethod.automationsDelete, ["id": .string(id)])["id"]?.stringValue ?? id
        printOut("deleted automation \(shortID(deleted))")
    case "discard":
        guard let reference = a.positional.first else { fail("usage: skydock automation discard <run>", code: 64) }
        let id = runID(matching: reference)
        _ = hubCall(DaemonMethod.automationsDiscardWorktree, ["runId": .string(id)], timeout: 60)
        printOut("discarded the worktree of run \(shortID(id))")
    default:
        fail("unknown automation command '\(action)'. Run 'skydock help'.", code: 64)
    }
}

/// The run a full or short id (as `skydock automation runs` prints it) names.
private func runID(matching reference: String) -> String {
    let runs = hubCall(DaemonMethod.automationsRuns, ["limit": 500])["runs"]?.arrayValue ?? []
    let ids = runs.compactMap { $0["id"]?.stringValue }.filter { $0.hasPrefix(reference.lowercased()) }
    guard ids.count == 1 else { fail(ids.isEmpty ? "no run starts with \(reference)" : "\(reference) matches \(ids.count) runs") }
    return ids[0]
}

// MARK: - providers

func cmdProviders(_ rest: [String]) {
    let a = Arguments(rest, booleanFlags: ["check", "json", "clear", "force"])
    if a.positional.first == "sign-in" || a.positional.first == "login" {
        guard a.positional.count == 2, let provider = AgentProvider(loose: a.positional[1]) else {
            fail("usage: skydock providers sign-in <claude|gpt|antigravity>", code: 64)
        }
        cmdSignIn(provider)
        return
    }
    if a.positional.first == "auth" {
        cmdAuth(a)
        return
    }
    if a.positional.first == "install" {
        var params: JSONValue = ["force": .bool(a.flags.contains("force"))]
        if a.positional.count == 2, a.positional[1] != "all" {
            guard let provider = AgentProvider(loose: a.positional[1]) else {
                fail("usage: skydock providers install [claude|gpt|gemini|antigravity|all] [--force]", code: 64)
            }
            params = params.setting("provider", to: .string(provider.rawValue))
        }
        FileHandle.standardError.write(Data("Installing… (the first install downloads a few hundred MB)\n".utf8))
        let providers = hubCall(DaemonMethod.providersInstall, params, timeout: 3600)["providers"]?.arrayValue ?? []
        if a.flags.contains("json") { printJSON(.array(providers)); return }
        if providers.isEmpty { printOut("Every agent runs a command of your own, so SkyDock has nothing to install.") }
        printProviders(providers)
        return
    }
    if a.positional.first == "auto-install" {
        guard a.positional.count == 2, ["on", "off"].contains(a.positional[1]) else {
            fail("usage: skydock providers auto-install on|off", code: 64)
        }
        let on = a.positional[1] == "on"
        _ = hubCall(DaemonMethod.providersSetAutoInstall, ["enabled": .bool(on)])
        printOut(on ? "SkyDock installs and updates its agents by itself." : "SkyDock installs agents only when you ask: skydock providers install")
        return
    }
    if a.positional.first == "key" {
        guard a.positional.count == 2, let provider = AgentProvider(loose: a.positional[1]) else {
            fail("usage: skydock providers key <claude|gpt|gemini|antigravity> [--clear]", code: 64)
        }
        let name = ProviderCatalog.profile(for: provider).apiKeySecret
        var value: String?
        if !a.flags.contains("clear") {
            if isatty(0) != 0 {
                guard let entered = getpass("\(provider.displayName) API key (not shown): ") else { fail("no key entered") }
                value = String(cString: entered)
            } else {
                value = readStdinIfPiped()
            }
            value = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value?.isEmpty == false else { fail("no key entered") }
        }
        _ = hubCall(DaemonMethod.secretsSet, .object(dropNils: [("name", .string(name)), ("value", value.map(JSONValue.string))]))
        printOut(value == nil ? "Removed the \(provider.displayName) key." : "Saved the \(provider.displayName) key in the Keychain.")
        return
    }
    if a.positional.first == "model" {
        guard (2...3).contains(a.positional.count), let provider = AgentProvider(loose: a.positional[1]) else {
            fail("usage: skydock providers model <claude|gpt|gemini|antigravity> [model] [--clear]", code: 64)
        }
        let all = (try? hubCall(DaemonMethod.providersSettings)["settings"]?.decode([ProviderSettings].self)) ?? []
        var settings = all.first { $0.provider == provider } ?? ProviderSettings(provider: provider)
        if a.positional.count == 3 || a.flags.contains("clear") {
            settings.defaultModel = a.flags.contains("clear") ? nil : a.positional[2]
            guard let json = try? JSONValue(encoding: settings) else { fail("couldn't encode the settings") }
            _ = hubCall(DaemonMethod.providersSetSettings, ["settings": json])
            printOut(settings.defaultModel.map { "New \(provider.displayName) chats start with \($0)." }
                     ?? "New \(provider.displayName) chats start with \(provider.agentName)'s own default.")
            return
        }
        let status = (try? hubCall(DaemonMethod.providersStatus)["providers"]?.decode([ProviderStatus].self))?
            .first { $0.provider == provider }
        printModels(status?.models ?? [], current: settings.defaultModel ?? status?.currentModel,
                    empty: "No models listed yet. Run: skydock providers --check")
        if settings.defaultModel == nil { printOut("(\(provider.agentName)'s own default is marked; set one with: skydock providers model \(provider.rawValue) <model>)") }
        return
    }
    let method = a.flags.contains("check") ? DaemonMethod.providersCheck : DaemonMethod.providersStatus
    let reply = hubCall(method, [:], timeout: 180)
    let providers = reply["providers"]?.arrayValue ?? []
    if a.flags.contains("json") { printJSON(.array(providers)); return }
    printProviders(providers)
    if reply["autoInstall"]?.boolValue == false {
        printOut("(SkyDock installs agents only when you ask: skydock providers install)")
    }
}

func printProviders(_ providers: [JSONValue]) {
    for p in providers {
        let status = try? p.decode(ProviderStatus.self)
        let name = status?.provider.displayName ?? "?"
        let adapter = status?.adapter
        let label: String
        switch p["state"]?.stringValue ?? "" {
        case "ready": label = "ready"
        case "found": label = "installed (run with --check to test it)"
        case "missing":
            if adapter?.state == .installing {
                label = "installing — " + (adapter?.detail ?? "")
            } else if adapter?.testedVersion != nil, let provider = status?.provider {
                label = "not installed — run: skydock providers install \(provider.rawValue)"
            } else {
                label = "not installed — " + (p["installHint"]?.stringValue ?? "")
            }
        case "needs_auth": label = "needs sign-in — " + (p["detail"]?.stringValue ?? "")
        default: label = "problem — " + (p["detail"]?.stringValue ?? "")
        }
        let key = p["hasAPIKey"]?.boolValue == true ? " · API key saved" : ""
        printOut("\(name.padding(toLength: 11, withPad: " ", startingAt: 0)) \(label)\(key)")
        if let line = adapter.flatMap(adapterLine) { printOut("    " + line) }
        if let command = p["command"]?.stringArrayValue, !command.isEmpty { printOut("    " + command.joined(separator: " ")) }
    }
}

/// Where the provider's agent comes from, and SkyDock's install of it.
func adapterLine(_ adapter: AdapterStatus) -> String? {
    switch adapter.state {
    case .installing where adapter.source != nil: return "updating — " + (adapter.detail ?? "")
    case .failed: return "SkyDock's install failed — " + (adapter.detail ?? "") + " (try again: skydock providers install)"
    default: break
    }
    switch adapter.source {
    case .skydock:
        let version = adapter.installedVersion ?? "?"
        return adapter.needsInstall ? "SkyDock's adapter \(version); \(adapter.testedVersion ?? "") is next"
            : "SkyDock's adapter \(version)"
    case .custom: return "your own command (Settings → AI → Agents)"
    case .pinned: return "your own adapter in ~/.skydock/bin"
    case .system:
        return adapter.testedVersion.map { "found on your PATH (SkyDock's \($0) isn't installed)" } ?? "found on your PATH"
    case nil: return nil
    }
}

func printModels(_ models: [AgentModelInfo], current: String?, empty: String) {
    if models.isEmpty { printOut(empty); return }
    for model in models {
        let mark = model.id == current ? "●" : " "
        printOut("\(mark) \(model.id.padding(toLength: max(20, model.id.count), withPad: " ", startingAt: 0))  \(model.name)"
                 + (model.detail.map { " — \($0)" } ?? ""))
    }
}

// MARK: - mcp

func cmdMCP(_ rest: [String]) -> Never {
    let a = Arguments(rest, booleanFlags: ["rotate", "json"])
    if a.positional.first == "endpoint" {
        let endpoint = hubCall(DaemonMethod.mcpEndpoint, ["rotate": .bool(a.flags.contains("rotate"))])
        if a.flags.contains("json") { printJSON(endpoint); exit(0) }
        printOut("URL:    \(endpoint["url"]?.stringValue ?? "(not running)")")
        printOut("Header: Authorization: Bearer \(endpoint["token"]?.stringValue ?? "")")
        printOut("Stdio:  skydock mcp")
        exit(0)
    }
    // Stdio bridge for other apps (their own MCP client config runs `skydock mcp`).
    exit(MCPStdioBridge.run(token: ProcessInfo.processInfo.environment["SKYDOCK_MCP_TOKEN"]))
}

// MARK: - daemon

/// Where `skydockd` is: next to this program (development builds), or in SkyDock.app.
func locateDaemon() -> String? {
    if let explicit = ProcessInfo.processInfo.environment["SKYDOCKD_PATH"], FileManager.default.isExecutableFile(atPath: explicit) {
        return explicit
    }
    let me = (invokedExecutablePath() as NSString).resolvingSymlinksInPath
    let folder = (me as NSString).deletingLastPathComponent
    let candidates = [
        folder + "/skydockd",                                       // .build/debug, a plain install
        (folder as NSString).deletingLastPathComponent + "/MacOS/skydockd",   // SkyDock.app/Contents/Helpers → MacOS
        "/Applications/SkyDock.app/Contents/MacOS/skydockd",
        NSHomeDirectory() + "/Applications/SkyDock.app/Contents/MacOS/skydockd",
    ]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
}

func daemonIsRunning() -> Bool {
    (try? DaemonConnection.oneShot(DaemonMethod.hello, timeout: 2)) != nil
}

func startDaemon() {
    #if os(macOS)
    // Prefer launchd, when SkyDock registered the service.
    let kick = Process()
    kick.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    kick.arguments = ["kickstart", "gui/\(getuid())/\(DaemonProtocol.launchAgentLabel)"]
    kick.standardOutput = FileHandle.nullDevice
    kick.standardError = FileHandle.nullDevice
    // waitUntilExit on a process that never started raises (and crashes the CLI).
    if (try? kick.run()) != nil {
        kick.waitUntilExit()
    }
    if kick.processIdentifier != 0, !kick.isRunning, kick.terminationStatus == 0 {
        for _ in 0..<50 where !daemonIsRunning() { usleep(100_000) }
        if daemonIsRunning() { return }
    }
    #endif
    guard let path = locateDaemon() else { fail("couldn't find skydockd. Open SkyDock and turn on the Agent Hub.") }
    spawnService([path, "run"])
    for _ in 0..<50 where !daemonIsRunning() { usleep(100_000) }
    if !daemonIsRunning() { fail("skydockd didn't start; see \(SkyDockHome.logsDirectory())") }
}

#if canImport(Darwin)
private let spawnInNewSession = Int16(POSIX_SPAWN_SETSID)
#else
/// glibc's POSIX_SPAWN_SETSID (glibc 2.26 and later). Its header defines it only under
/// _GNU_SOURCE, which Swift's Glibc module doesn't set, so the name isn't visible from Swift.
private let spawnInNewSession: Int16 = 0x80
#endif

/// Starts the service in its own session with no terminal, so it outlives this shell and logs
/// to its file.
func spawnService(_ argv: [String]) {
    #if canImport(Darwin)
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    #else
    var actions = posix_spawn_file_actions_t()
    var attributes = posix_spawnattr_t()
    #endif
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)
    defer {
        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attributes)
    }
    for fd: Int32 in [0, 1, 2] {
        posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
    }
    posix_spawnattr_setflags(&attributes, spawnInNewSession)
    var cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    defer { cArgs.forEach { free($0) } }
    var pid = pid_t()
    _ = posix_spawn(&pid, argv[0], &actions, &attributes, &cArgs, environ)
}

func cmdDaemon(_ rest: [String]) {
    let a = Arguments(rest, booleanFlags: ["json"])
    switch a.positional.first ?? "status" {
    case "status":
        guard daemonIsRunning() else { printOut("not running"); exit(3) }
        let status = hubCall(DaemonMethod.status)
        if a.flags.contains("json") { printJSON(status); return }
        printOut("""
        running: skydockd \(status["version"]?.stringValue ?? "") (pid \(status["pid"]?.intValue ?? 0))
        chats: \(status["runningChats"]?.intValue ?? 0) running · \(status["waitingChats"]?.intValue ?? 0) waiting · \(status["agentProcesses"]?.intValue ?? 0) agents
        mcp: \(status["mcpURL"]?.stringValue ?? "off")\(status["a2aServerURL"]?.stringValue.map { "\na2a: \($0)" } ?? "")
        keeping the Mac awake: \(status["preventingSleep"]?.boolValue == true ? "yes" : "no")
        """)
    case "start":
        if daemonIsRunning() { printOut("already running"); return }
        startDaemon()
        printOut("started")
    case "stop":
        guard daemonIsRunning() else { printOut("not running"); return }
        _ = hubCall(DaemonMethod.shutdown, ["restart": false])
        printOut("stopped")
    case "restart":
        if daemonIsRunning() {
            _ = hubCall(DaemonMethod.shutdown, ["restart": true])
            for _ in 0..<30 where daemonIsRunning() { usleep(100_000) }
        }
        for _ in 0..<20 where !daemonIsRunning() { usleep(100_000) }   // launchd brings it back by itself
        if !daemonIsRunning() { startDaemon() }
        printOut("restarted")
    default:
        fail("usage: skydock daemon status|start|stop|restart", code: 64)
    }
}
