import Foundation
import SkyDockKit

// Shared context from the command line: the notes and artifacts agents share, handing a chat
// to another agent, and signing in to a provider with its own account.

let contextUsage = """
SHARED CONTEXT (notes and artifacts every agent can use)
  skydock memory list [--chat C | --folder PATH] [--scope global|workspace|task] [--query TEXT] [--deleted] [--json]
  skydock memory add <key> <text…> [--scope global|workspace|task] [--folder PATH | --chat C] [--tags a,b] [--pin]
  skydock memory rm|restore|pin|unpin <note id>
  skydock artifacts list [--chat C | --folder PATH] [--json]
  skydock artifacts show <artifact id> | rm <artifact id>
  skydock chat handoff <chat> <claude|gpt|gemini|antigravity> [instruction…] [--preview] [--wait] [--mode M] [--model M]
  skydock providers sign-in <claude|gpt|antigravity>     Sign in with your own account, in Terminal
  skydock providers auth <provider> chats|automations auto|subscription|api-key|gateway [--model <gateway model>]
"""

/// `--chat` (an id or its start) or `--folder` (default: here) as request parameters.
func contextScopeParams(_ a: Arguments, defaultToHere: Bool) -> [(String, JSONValue?)] {
    if let chat = a.options["chat"] { return [("chatId", .string(resolveChat(chat)))] }
    if let folder = a.options["folder"] ?? (defaultToHere ? FileManager.default.currentDirectoryPath : nil) {
        let expanded = (folder as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : FileManager.default.currentDirectoryPath + "/" + expanded
        return [("workspacePath", .string(absolute))]
    }
    return []
}

func cmdMemory(_ rest: [String]) {
    guard let action = rest.first else { printOut(contextUsage); return }
    let a = Arguments(Array(rest.dropFirst()), booleanFlags: ["json", "pin", "deleted", "all"])
    switch action {
    case "list", "ls", "search":
        let everywhere = a.flags.contains("all") || (a.options["chat"] == nil && a.options["folder"] == nil && action != "search")
        var params: [(String, JSONValue?)] = everywhere ? [] : contextScopeParams(a, defaultToHere: true)
        let query = a.options["query"] ?? (action == "search" ? a.positional.joined(separator: " ") : nil)
        params += [("scope", a.options["scope"].map(JSONValue.string)), ("query", query.map(JSONValue.string)),
                   ("includeDeleted", .bool(a.flags.contains("deleted")))]
        let entries = hubCall(DaemonMethod.memoryList, .object(dropNils: params))["entries"] ?? []
        if a.flags.contains("json") { printJSON(entries); return }
        let notes = (try? entries.decode([MemoryEntry].self)) ?? []
        if notes.isEmpty { printOut("No notes."); return }
        for note in notes {
            let flags = (note.pinned ? " 📌" : "") + (note.deletedAt != nil ? " (deleted)" : "")
            let place = note.scope == .workspace ? tilde(note.scopeID) : note.scope.rawValue
            printOut("\(shortID(String(note.id.dropFirst(4))))  [\(place)] \(note.key)\(flags) · v\(note.version) · \(note.source)")
            printOut("    " + Format.summarize(note.content, limit: 160))
        }

    case "add", "write", "set":
        guard a.positional.count >= 2 else { fail("usage: skydock memory add <key> <text…> [--scope workspace]", code: 64) }
        let scope = a.options["scope"] ?? "workspace"
        guard MemoryScope(rawValue: scope) != nil else { fail("--scope must be global, workspace or task", code: 64) }
        let tags = (a.options["tags"] ?? "").split(separator: ",").map { JSONValue.string(String($0)) }
        var params = contextScopeParams(a, defaultToHere: scope == "workspace")
        params += [("scope", .string(scope)), ("key", .string(a.positional[0])),
                   ("content", .string(a.positional.dropFirst().joined(separator: " "))), ("tags", .array(tags)),
                   ("pinned", a.flags.contains("pin") ? .bool(true) : nil)]
        let entry = hubCall(DaemonMethod.memoryWrite, .object(dropNils: params))["entry"] ?? [:]
        printOut("Saved “\(entry["key"]?.stringValue ?? "")” (version \(entry["version"]?.intValue ?? 1)).")

    case "rm", "delete", "restore", "pin", "unpin":
        guard let reference = a.positional.first else { fail("usage: skydock memory \(action) <note id>", code: 64) }
        let id = resolveNote(reference)
        switch action {
        case "pin", "unpin":
            _ = hubCall(DaemonMethod.memoryPin, ["id": .string(id), "pinned": .bool(action == "pin")])
            printOut(action == "pin" ? "Pinned: agents get it up front." : "Unpinned.")
        default:
            _ = hubCall(DaemonMethod.memoryDelete, ["id": .string(id), "restore": .bool(action == "restore")])
            printOut(action == "restore" ? "Restored." : "Deleted. Undo with: skydock memory restore \(shortID(String(id.dropFirst(4))))")
        }

    default:
        fail("unknown memory command '\(action)'. Run 'skydock help'.", code: 64)
    }
}

/// A note's id from its full form or the start of what `memory list` prints.
func resolveNote(_ reference: String) -> String {
    if reference.hasPrefix("mem_"), reference.count > 30 { return reference }
    let wanted = reference.hasPrefix("mem_") ? reference : "mem_" + reference
    let all = (try? hubCall(DaemonMethod.memoryList, ["includeDeleted": true, "limit": 1000])["entries"]?
        .decode([MemoryEntry].self)) ?? []
    let matches = all.filter { $0.id.hasPrefix(wanted) }
    guard matches.count == 1 else { fail(matches.isEmpty ? "no note '\(reference)'" : "'\(reference)' matches several notes") }
    return matches[0].id
}

func cmdArtifacts(_ rest: [String]) {
    guard let action = rest.first else { printOut(contextUsage); return }
    let a = Arguments(Array(rest.dropFirst()), booleanFlags: ["json"])
    switch action {
    case "list", "ls":
        let list = hubCall(DaemonMethod.artifactsList, .object(dropNils: contextScopeParams(a, defaultToHere: false)))["artifacts"] ?? []
        if a.flags.contains("json") { printJSON(list); return }
        let artifacts = (try? list.decode([ArtifactRecord].self)) ?? []
        if artifacts.isEmpty { printOut("No artifacts."); return }
        for artifact in artifacts {
            printOut("\(artifact.id)  \(artifact.name) (\(artifact.kind), \(artifact.lineCount) lines, by \(artifact.source))")
            printOut("    " + artifact.summary)
        }
    case "show", "cat":
        guard let id = a.positional.first else { fail("usage: skydock artifacts show <artifact id>", code: 64) }
        var offset = 0
        while true {
            let page = hubCall(DaemonMethod.artifactsGet, ["id": .string(id), "offsetLines": JSONValue(offset)])
            printOut(page["content"]?.stringValue ?? "")
            guard let next = page["nextOffset"]?.intValue else { break }
            offset = next
        }
    case "rm", "delete":
        guard let id = a.positional.first else { fail("usage: skydock artifacts rm <artifact id>", code: 64) }
        _ = hubCall(DaemonMethod.artifactsDelete, ["id": .string(id)])
        printOut("Deleted.")
    default:
        fail("unknown artifacts command '\(action)'. Run 'skydock help'.", code: 64)
    }
}

/// `skydock chat handoff <chat> <provider> [instruction…]`.
func cmdHandoff(_ a: Arguments) {
    guard a.positional.count >= 2, let provider = AgentProvider(loose: a.positional[1]) else {
        fail("usage: skydock chat handoff <chat> <claude|gpt|gemini|antigravity> [instruction…]", code: 64)
    }
    let id = resolveChat(a.positional[0])
    var instruction = a.positional.dropFirst(2).joined(separator: " ")
    if instruction.isEmpty { instruction = readStdinIfPiped() }
    let preview = a.flags.contains("preview")
    let reply = hubCall(DaemonMethod.sessionsHandoff, .object(dropNils: [
        ("id", .string(id)), ("to", .string(provider.rawValue)), ("instruction", .string(instruction)),
        ("preview", .bool(preview)), ("mode", a.options["mode"].map(JSONValue.string)),
        ("model", a.options["model"].map(JSONValue.string)),
    ]), timeout: 120)
    if preview || a.flags.contains("json") {
        printOut(reply["markdown"]?.stringValue ?? "")
        return
    }
    let next = reply[path: "session", "id"]?.stringValue ?? ""
    if a.flags.contains("wait") { waitAndPrint(next) }
    printOut("\(next)  \(provider.displayName) took over — follow it with: skydock chat show \(shortID(next))")
}

/// `skydock providers sign-in <provider>`: runs the provider's own sign-in in Terminal.
func cmdSignIn(_ provider: AgentProvider) {
    let reply = hubCall(DaemonMethod.providersSignInCommand, ["provider": .string(provider.rawValue)])
    guard let path = reply["path"]?.stringValue else { fail("no sign-in for \(provider.displayName)") }
    #if os(macOS)
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-a", "Terminal", path]
    if (try? open.run()) != nil { open.waitUntilExit() }
    printOut("Opened Terminal to sign in to \(provider.displayName). Then run: skydock providers --check")
    #else
    printOut("Run this to sign in: " + (reply["command"]?.stringArrayValue ?? []).map(Format.shellQuoted).joined(separator: " "))
    #endif
}

/// `skydock providers auth <provider> chats|automations auto|subscription|api-key|gateway [--model <name>]`.
func cmdAuth(_ a: Arguments) {
    guard a.positional.count == 4, let provider = AgentProvider(loose: a.positional[1]),
          ["chats", "automations"].contains(a.positional[2]),
          let source = AuthSource(rawValue: a.positional[3].replacingOccurrences(of: "-", with: "_")) else {
        fail("usage: skydock providers auth <provider> chats|automations auto|subscription|api-key|gateway [--model <gateway model>]",
             code: 64)
    }
    guard AuthSource.options(for: provider).contains(source) else {
        fail("\(provider.agentName) can't use the SkyDock gateway yet.", code: 64)
    }
    let all = (try? hubCall(DaemonMethod.providersSettings)["settings"]?.decode([ProviderSettings].self)) ?? []
    var settings = all.first { $0.provider == provider } ?? ProviderSettings(provider: provider)
    if a.positional[2] == "chats" { settings.chatAuth = source } else { settings.automationAuth = source }
    // `--model skydock/smart` sends every model the agent asks for there; `--model ""` goes back to its own names.
    if let model = a.options["model"] { settings.gatewayModel = model.isEmpty ? nil : model }
    guard let json = try? JSONValue(encoding: settings) else { fail("couldn't encode the settings") }
    _ = hubCall(DaemonMethod.providersSetSettings, ["settings": json])
    var line = "\(provider.displayName) \(a.positional[2]) now sign in with: \(source.title)"
    if source == .gateway {
        let profile = ProviderCatalog.profile(for: provider)
        line += settings.gatewayModel.map { ", model \($0)" }
            ?? profile.defaultGatewayModel.map { ", model \($0)" } ?? ", with \(provider.agentName)'s own model names"
    }
    printOut(line + ".")
}
