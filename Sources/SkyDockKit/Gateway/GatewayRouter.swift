import Foundation

/// Turns the model a client asked for into the providers and models to try, in order.
///
/// - `skydock/<route>` (or a route's bare name): the route's targets.
/// - `skydock/auto` and `skydock/local` work without a route: every enabled provider's default
///   model (only providers on this Mac for `local`), in the order the providers are listed.
/// - `<provider>/<model>`: that provider (the rest may contain slashes: `openrouter/meta/llama`).
/// - a bare model name (including one like `openai/gpt-4o` whose first part isn't an enabled
///   provider): every enabled provider that lists it.
public enum GatewayRouter {
    public static let prefix = "skydock/"

    /// A path that starts `/model/<model>` (the model percent-encoded) sends every request
    /// through it to that model, whatever model the request names. Agents that ask for models of
    /// their own (Codex, Gemini CLI, Antigravity) are pointed at SkyDock this way.
    static let pinnedPrefix = "/model/"

    /// The base URL that sends every request to `model` (or as asked, without one).
    public static func baseURL(origin: String, model: String?) -> String {
        guard let model, !model.isEmpty else { return origin }
        let encoded = model.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? model
        return origin + pinnedPrefix + encoded
    }

    /// The pinned model and the rest of the path, for a path that starts `/model/<model>/`.
    public static func pinnedModel(in path: String) -> (model: String, rest: String)? {
        guard path.hasPrefix(pinnedPrefix) else { return nil }
        let tail = path.dropFirst(pinnedPrefix.count)
        guard let slash = tail.firstIndex(of: "/"),
              let model = String(tail[..<slash]).removingPercentEncoding, !model.isEmpty else { return nil }
        return (model, String(tail[slash...]))
    }

    public struct NotFound: Error, Equatable, CustomStringConvertible {
        public let model: String
        public var description: String { "No provider is set up for “\(model)”." }
    }

    public static func targets(for model: String, in config: GatewayConfig) throws -> [GatewayTarget] {
        let enabled = config.providers.filter(\.enabled)
        let isEnabled: (String) -> Bool = { id in enabled.contains { $0.id == id } }
        var name = model.trimmingCharacters(in: .whitespaces)
        let virtual = name.hasPrefix(prefix)
        if virtual { name = String(name.dropFirst(prefix.count)) }
        guard !name.isEmpty else { throw NotFound(model: model) }

        if let route = config.route(name.lowercased()) {
            let targets = route.targets.filter { isEnabled($0.provider) }
            guard !targets.isEmpty else { throw NotFound(model: model) }
            return targets
        }
        if name == "auto" || name == "local" {
            let targets = enabled.filter { name == "auto" || $0.isLocal }.compactMap { provider in
                provider.models.first.map { GatewayTarget(provider: provider.id, model: $0) }
            }
            guard !targets.isEmpty else { throw NotFound(model: model) }
            return targets
        }
        if virtual { throw NotFound(model: model) }

        if let slash = name.firstIndex(of: "/") {
            let providerID = String(name[..<slash])
            let rest = String(name[name.index(after: slash)...])
            // A provider that's turned off falls through to the lookup below: OpenRouter's
            // model names start with a maker's name ("openai/gpt-4o"), which may also be a
            // provider of the person's own.
            if let provider = config.provider(providerID), provider.enabled, !rest.isEmpty {
                return [GatewayTarget(provider: provider.id, model: rest)]
            }
        }
        let targets = enabled.filter { $0.models.contains(name) }.map { GatewayTarget(provider: $0.id, model: name) }
        guard !targets.isEmpty else { throw NotFound(model: model) }
        return targets
    }

    /// Every model name a client can use, for `GET /v1/models`.
    public static func modelList(_ config: GatewayConfig) -> [(id: String, ownedBy: String)] {
        var list: [(String, String)] = []
        var seen = Set<String>()
        func add(_ id: String, _ owner: String) {
            if seen.insert(id).inserted { list.append((id, owner)) }
        }
        for route in config.routes where route.targets.contains(where: { config.provider($0.provider)?.enabled == true }) {
            add(prefix + route.name, "skydock")
        }
        let enabled = config.providers.filter(\.enabled)
        if enabled.contains(where: { !$0.models.isEmpty }) { add(prefix + "auto", "skydock") }
        if enabled.contains(where: { $0.isLocal && !$0.models.isEmpty }) { add(prefix + "local", "skydock") }
        for provider in enabled {
            for model in provider.models { add("\(provider.id)/\(model)", provider.id) }
        }
        return list
    }
}
