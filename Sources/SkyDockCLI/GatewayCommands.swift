import Foundation
import SkyDockKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// `skydock gateway`: the local LLM gateway, an OpenAI-compatible endpoint on this Mac in front
// of the person's own provider keys.

let gatewayUsage = """
LLM GATEWAY (an OpenAI-compatible endpoint on this Mac, in front of your own provider keys)
  skydock gateway [status] [--json]                Whether it runs, its URL, providers and usage
  skydock gateway on [--port N] | off
  skydock gateway token [--rotate]                 The API key apps send to the gateway
  skydock gateway add <preset> [--id ID] [--name NAME] [--url URL] [--format openai|anthropic]
                                                   Presets: \(GatewayPresets.all.map(\.id).joined(separator: ", ")), custom
  skydock gateway remove|enable|disable <provider>
  skydock gateway key <provider> [--clear]         Save the provider's API key (asked for, not echoed)
  skydock gateway models <provider> [--refresh]    The provider's models (the first is its default)
  skydock gateway default <provider> <model>
  skydock gateway route <name> <provider/model>…   A named model (skydock/<name>) tried in order
  skydock gateway route <name> --clear
  skydock gateway limits <provider> [--rpm N] [--rpd N] [--tpm N] [--tpd N] [--daily USD] [--monthly USD] [--clear]
  skydock gateway price <provider> <model> <input USD per 1M tokens> <output USD per 1M tokens>
  skydock gateway log [--limit N] [--json]         Recent requests (no message text is ever kept)
  skydock gateway usage [24h|7d|30d] [--json]      Requests, tokens, cost and speed, per provider and model
"""

private func gatewayConfig() -> GatewayConfig {
    let status = hubCall(DaemonMethod.gatewayStatus)
    guard let config = try? status["config"]?.decode(GatewayConfig.self) else { fail("the agent service sent no gateway settings") }
    return config
}

@discardableResult
private func saveGateway(_ config: GatewayConfig) -> JSONValue {
    guard let json = try? JSONValue(encoding: config) else { fail("couldn't encode the settings") }
    return hubCall(DaemonMethod.gatewaySetConfig, ["config": json])
}

private func requireProvider(_ config: GatewayConfig, _ id: String?) -> Int {
    guard let id, let index = config.providers.firstIndex(where: { $0.id == id }) else {
        fail("no provider called \(id ?? "?"); see skydock gateway status", code: 64)
    }
    return index
}

/// Lists a provider's models, saying what went wrong instead of failing the command.
private func refreshQuietly(_ provider: GatewayProvider) {
    do {
        let models = try DaemonConnection.oneShot(DaemonMethod.gatewayRefreshModels, ["provider": .string(provider.id)], timeout: 60)
        printOut("\(provider.name) lists \(models["models"]?.arrayValue?.count ?? 0) models.")
    } catch let error as JSONRPCError {
        printOut("Couldn't list \(provider.name)'s models yet: \(error.message)")
    } catch {
        printOut("Couldn't list \(provider.name)'s models yet: \(error)")
    }
}

private func printGatewayStatus(_ status: JSONValue) {
    let running = status["running"]?.boolValue == true
    if status["enabled"]?.boolValue != true {
        printOut("gateway: off (skydock gateway on)")
    } else if running {
        printOut("gateway: \(status["url"]?.stringValue ?? "")   (API key: skydock gateway token)")
    } else {
        printOut("gateway: not running — \(status["error"]?.stringValue ?? "see the agent service log")")
    }
    let providers = status["providers"]?.arrayValue ?? []
    if providers.isEmpty { printOut("providers: none yet (skydock gateway add <preset>)") }
    for p in providers {
        let id = p["id"]?.stringValue ?? "?"
        var notes: [String] = []
        if p["enabled"]?.boolValue == false { notes.append("off") }
        if p["needsKey"]?.boolValue == true, p["keySet"]?.boolValue != true { notes.append("no key") }
        if let blocked = p["blocked"]?.stringValue { notes.append("paused: \(blocked)") }
        let usage = p["usage"]
        let models = p["models"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let usageText = "\(usage?["requestsLastDay"]?.intValue ?? 0) req/24h · \(usage?["tokensLastDay"]?.intValue ?? 0) tok/24h"
            + ((usage?["costThisMonth"]?.doubleValue ?? 0) > 0 ? String(format: " · $%.2f this month", usage?["costThisMonth"]?.doubleValue ?? 0) : "")
        printOut("  \(id.padding(toLength: 12, withPad: " ", startingAt: 0)) \(models.first ?? "(no models)")"
                 + (models.count > 1 ? " +\(models.count - 1)" : "") + "   \(usageText)"
                 + (notes.isEmpty ? "" : "   [\(notes.joined(separator: ", "))]"))
    }
    let routes = (try? status["routes"]?.decode([GatewayRoute].self)) ?? []
    for route in routes {
        printOut("  skydock/\(route.name) → " + route.targets.map { "\($0.provider)/\($0.model)" }.joined(separator: " → "))
    }
}

func cmdGateway(_ rest: [String]) {
    let a = Arguments(rest, booleanFlags: ["json", "rotate", "clear", "refresh"])
    let action = a.positional.first ?? "status"
    let args = Array(a.positional.dropFirst())
    switch action {
    case "status":
        let status = hubCall(DaemonMethod.gatewayStatus)
        if a.flags.contains("json") { printJSON(status.removing("presets")); return }
        printGatewayStatus(status)

    case "on", "off":
        var config = gatewayConfig()
        config.enabled = action == "on"
        if let port = a.options["port"] {
            guard let value = Int(port) else { fail("--port takes a number", code: 64) }
            config.port = value
        }
        let status = saveGateway(config)
        printGatewayStatus(status)

    case "token":
        let token = hubCall(DaemonMethod.gatewayToken, ["rotate": .bool(a.flags.contains("rotate"))])
        if a.flags.contains("json") { printJSON(token); return }
        printOut("Base URL: \(token["url"]?.stringValue ?? "(off: skydock gateway on)")")
        printOut("API key:  \(token["token"]?.stringValue ?? "")")

    case "add":
        guard let presetID = args.first else { fail("usage: skydock gateway add <preset> [--id ID] [--url URL]", code: 64) }
        var config = gatewayConfig()
        var provider: GatewayProvider
        if let preset = GatewayPresets.preset(presetID) {
            provider = GatewayProvider(preset: preset)
        } else if presetID == "custom" {
            guard let url = a.options["url"] else { fail("a custom provider needs --url", code: 64) }
            provider = GatewayProvider(id: a.options["id"] ?? "custom", name: a.options["name"] ?? "Custom", baseURL: url)
        } else {
            fail("unknown preset \(presetID); presets: \(GatewayPresets.all.map(\.id).joined(separator: ", ")), custom", code: 64)
        }
        if let id = a.options["id"] { provider.id = id }
        if let name = a.options["name"] { provider.name = name }
        if let url = a.options["url"] { provider.baseURL = url }
        if let format = a.options["format"] {
            guard let value = GatewayWireFormat(rawValue: format) else { fail("--format is openai or anthropic", code: 64) }
            provider.format = value
        }
        config.providers.append(provider)
        saveGateway(config)
        printOut("Added \(provider.name) as “\(provider.id)”." + (provider.needsKey ? " Next: skydock gateway key \(provider.id)" : ""))
        // Local servers need no key, and agents' keys are shared: try to list models now.
        if !provider.needsKey || !provider.keySecret.hasPrefix("gateway.") { refreshQuietly(provider) }

    case "remove", "enable", "disable":
        var config = gatewayConfig()
        let index = requireProvider(config, args.first)
        let name = config.providers[index].name
        switch action {
        case "remove":
            let id = config.providers[index].id
            config.providers.remove(at: index)
            config.routes = config.routes.compactMap { route in
                var route = route
                route.targets.removeAll { $0.provider == id }
                return route.targets.isEmpty ? nil : route
            }
        default:
            config.providers[index].enabled = action == "enable"
        }
        saveGateway(config)
        printOut(action == "remove" ? "Removed \(name) (its key stays in the Keychain)." : "\(name) is \(action == "enable" ? "on" : "off").")

    case "key":
        let config = gatewayConfig()
        let provider = config.providers[requireProvider(config, args.first)]
        var value: String?
        if !a.flags.contains("clear") {
            if isatty(0) != 0 {
                guard let entered = getpass("\(provider.name) API key (not shown): ") else { fail("no key entered") }
                value = String(cString: entered)
            } else {
                value = readStdinIfPiped()
            }
            value = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value?.isEmpty == false else { fail("no key entered") }
        }
        _ = hubCall(DaemonMethod.gatewaySetKey, .object(dropNils: [("provider", .string(provider.id)),
                                                                  ("value", value.map(JSONValue.string))]))
        printOut(value == nil ? "Removed the \(provider.name) key." : "Saved the \(provider.name) key in the Keychain.")
        if value != nil { refreshQuietly(provider) }

    case "models":
        let config = gatewayConfig()
        let provider = config.providers[requireProvider(config, args.first)]
        let models: [String]
        if a.flags.contains("refresh") {
            models = hubCall(DaemonMethod.gatewayRefreshModels, ["provider": .string(provider.id)], timeout: 60)["models"]?
                .arrayValue?.compactMap(\.stringValue) ?? []
        } else {
            models = provider.models
        }
        if models.isEmpty { printOut("No models yet: skydock gateway models \(provider.id) --refresh") }
        for (index, model) in models.enumerated() { printOut((index == 0 ? "* " : "  ") + model) }

    case "default":
        guard args.count == 2 else { fail("usage: skydock gateway default <provider> <model>", code: 64) }
        var config = gatewayConfig()
        let index = requireProvider(config, args[0])
        config.providers[index].models.removeAll { $0 == args[1] }
        config.providers[index].models.insert(args[1], at: 0)
        saveGateway(config)
        printOut("\(config.providers[index].name) now defaults to \(args[1]).")

    case "route":
        guard let name = args.first else { fail("usage: skydock gateway route <name> <provider/model>…", code: 64) }
        var config = gatewayConfig()
        let routeName = name.hasPrefix(GatewayRouter.prefix) ? String(name.dropFirst(GatewayRouter.prefix.count)) : name
        config.routes.removeAll { $0.name == routeName.lowercased() }
        if !a.flags.contains("clear") {
            let targets = args.dropFirst().map { item -> GatewayTarget in
                guard let slash = item.firstIndex(of: "/") else { fail("“\(item)” isn't provider/model", code: 64) }
                return GatewayTarget(provider: String(item[..<slash]), model: String(item[item.index(after: slash)...]))
            }
            guard !targets.isEmpty else { fail("name at least one provider/model", code: 64) }
            config.routes.append(GatewayRoute(name: routeName, targets: targets))
        }
        saveGateway(config)
        printOut(a.flags.contains("clear") ? "Removed skydock/\(routeName)." : "skydock/\(routeName) is ready.")

    case "limits":
        var config = gatewayConfig()
        let index = requireProvider(config, args.first)
        var limits = a.flags.contains("clear") ? GatewayLimits() : config.providers[index].limits
        func number(_ key: String) -> Int? {
            guard let text = a.options[key] else { return nil }
            guard let value = Int(text), value > 0 else { fail("--\(key) takes a whole number above 0", code: 64) }
            return value
        }
        func dollars(_ key: String) -> Double? {
            guard let text = a.options[key] else { return nil }
            guard let value = Double(text), value > 0 else { fail("--\(key) takes an amount above 0", code: 64) }
            return value
        }
        if let v = number("rpm") { limits.requestsPerMinute = v }
        if let v = number("rpd") { limits.requestsPerDay = v }
        if let v = number("tpm") { limits.tokensPerMinute = v }
        if let v = number("tpd") { limits.tokensPerDay = v }
        if let v = dollars("daily") { limits.dailyBudget = v }
        if let v = dollars("monthly") { limits.monthlyBudget = v }
        config.providers[index].limits = limits
        saveGateway(config)
        printOut("Saved \(config.providers[index].name)'s limits.")

    case "price":
        guard args.count == 4, let input = Double(args[2]), let output = Double(args[3]) else {
            fail("usage: skydock gateway price <provider> <model> <input USD per 1M> <output USD per 1M>", code: 64)
        }
        var config = gatewayConfig()
        let index = requireProvider(config, args[0])
        config.providers[index].prices[args[1]] = GatewayModelPrice(input: input, output: output)
        saveGateway(config)
        printOut("Saved the price of \(args[1]).")

    case "log":
        let limit = Int(a.options["limit"] ?? "") ?? 20
        let requests = hubCall(DaemonMethod.gatewayRequests, ["limit": JSONValue(limit)])["requests"] ?? []
        if a.flags.contains("json") { printJSON(requests); return }
        let list = (try? requests.decode([GatewayRequestRecord].self)) ?? []
        if list.isEmpty { printOut("No requests yet.") }
        for r in list {
            let who = r.provider.map { "\($0)/\(r.model ?? "")" } ?? "—"
            let cost = r.cost.map { String(format: " $%.4f", $0) } ?? ""
            let tokens = "\(r.inputTokens)+\(r.outputTokens)\(r.estimated ? "~" : "") tok"
            printOut("\(relativeTime(r.startedAt.timeIntervalSince1970).padding(toLength: 9, withPad: " ", startingAt: 0)) \(r.status) "
                     + "\(r.requestedModel) → \(who)  \(tokens)  \(r.durationMs)ms\(cost)"
                     + (r.attempts.count > 1 ? "  (tried \(r.attempts.map { "\($0.provider):\($0.outcome)" }.joined(separator: ", ")))" : ""))
        }

    case "usage":
        let window = a.positional.first.flatMap(GatewayUsageWindow.init(loose:)) ?? .day
        if a.positional.first != nil, GatewayUsageWindow(loose: a.positional[0]) == nil {
            fail("usage: skydock gateway usage [24h|7d|30d] [--json]", code: 64)
        }
        let value = hubCall(DaemonMethod.gatewayUsage, ["window": .string(window.rawValue)])["report"] ?? [:]
        if a.flags.contains("json") { printJSON(value); return }
        guard let report = try? value.decode(GatewayUsageReport.self) else { fail("the agent service sent no usage report") }
        printOut(gatewayUsageText(report))

    case "help":
        printOut(gatewayUsage)

    default:
        fail("unknown gateway command '\(action)'.\n\n" + gatewayUsage, code: 64)
    }
}

/// The usage report as lines for Terminal.
func gatewayUsageText(_ report: GatewayUsageReport) -> String {
    var lines = ["Last \(report.window.title.lowercased()): " + GatewayUsageReport.line(report.total)]
    if let speed = GatewayUsageReport.speed(report.total) { lines.append("  " + speed) }
    if report.total.requests == 0 { return lines.joined(separator: "\n") }
    lines.append("")
    for provider in report.providers {
        lines.append((provider.id.isEmpty ? "Not answered" : provider.id) + "  " + GatewayUsageReport.line(provider.stats)
                     + (GatewayUsageReport.speed(provider.stats).map { "  (\($0))" } ?? ""))
        for model in provider.models where !(provider.models.count == 1 && model.stats == provider.stats) {
            lines.append("  \(model.model)  " + GatewayUsageReport.line(model.stats))
        }
    }
    if report.truncated { lines.append("\n(Only the newest requests were counted.)") }
    return lines.joined(separator: "\n")
}
