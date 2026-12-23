import Foundation

// The local LLM gateway: one OpenAI-compatible endpoint on this Mac (`http://127.0.0.1:<port>/v1`)
// in front of the person's own provider accounts. SkyDock keeps one key per provider, in the
// Keychain; it never pools accounts or rotates keys to get around a provider's limits.

/// How a provider's API is spoken.
public enum GatewayWireFormat: String, Codable, Sendable, CaseIterable {
    /// `POST /chat/completions` (OpenAI and the many services compatible with it).
    case openAI = "openai"
    /// `POST /messages` (Anthropic).
    case anthropic
}

/// A provider SkyDock knows how to reach. Model names aren't built in: they come from the
/// provider's own `GET /models` (or the person types them), so the list never goes stale.
public struct GatewayPreset: Equatable, Sendable {
    public let id: String
    public let name: String
    public let baseURL: String
    public let format: GatewayWireFormat
    public let needsKey: Bool
    /// Runs on this Mac (Ollama, LM Studio).
    public let isLocal: Bool
    /// Where the person makes a key.
    public let keysURL: String?
    /// Something worth knowing before using it.
    public let note: String?
    /// The Keychain secret already used for this provider's agents, so one key serves both.
    public let sharedSecret: String?
    /// Accepts `stream_options.include_usage`, so streamed answers report real token counts.
    public let reportsStreamUsage: Bool
}

public enum GatewayPresets {
    public static let all: [GatewayPreset] = [
        GatewayPreset(id: "openai", name: "OpenAI", baseURL: "https://api.openai.com/v1", format: .openAI, needsKey: true,
                      isLocal: false, keysURL: "https://platform.openai.com/api-keys", note: nil,
                      sharedSecret: "OPENAI_API_KEY", reportsStreamUsage: true),
        GatewayPreset(id: "anthropic", name: "Anthropic", baseURL: "https://api.anthropic.com/v1", format: .anthropic, needsKey: true,
                      isLocal: false, keysURL: "https://console.anthropic.com/settings/keys", note: nil,
                      sharedSecret: "ANTHROPIC_API_KEY", reportsStreamUsage: true),
        GatewayPreset(id: "google", name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                      format: .openAI, needsKey: true, isLocal: false, keysURL: "https://aistudio.google.com/apikey",
                      note: "On Google's free tier, prompts may be used to improve Google's products.",
                      sharedSecret: "GEMINI_API_KEY", reportsStreamUsage: true),
        GatewayPreset(id: "groq", name: "Groq", baseURL: "https://api.groq.com/openai/v1", format: .openAI, needsKey: true,
                      isLocal: false, keysURL: "https://console.groq.com/keys", note: nil, sharedSecret: nil,
                      reportsStreamUsage: true),
        GatewayPreset(id: "openrouter", name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", format: .openAI, needsKey: true,
                      isLocal: false, keysURL: "https://openrouter.ai/settings/keys", note: nil, sharedSecret: nil,
                      reportsStreamUsage: true),
        GatewayPreset(id: "mistral", name: "Mistral", baseURL: "https://api.mistral.ai/v1", format: .openAI, needsKey: true,
                      isLocal: false, keysURL: "https://console.mistral.ai/api-keys", note: nil, sharedSecret: nil,
                      reportsStreamUsage: false),
        GatewayPreset(id: "cerebras", name: "Cerebras", baseURL: "https://api.cerebras.ai/v1", format: .openAI, needsKey: true,
                      isLocal: false, keysURL: "https://cloud.cerebras.ai", note: nil, sharedSecret: nil,
                      reportsStreamUsage: false),
        GatewayPreset(id: "deepseek", name: "DeepSeek", baseURL: "https://api.deepseek.com/v1", format: .openAI, needsKey: true,
                      isLocal: false, keysURL: "https://platform.deepseek.com/api_keys", note: nil, sharedSecret: nil,
                      reportsStreamUsage: true),
        GatewayPreset(id: "ollama", name: "Ollama", baseURL: "http://127.0.0.1:11434/v1", format: .openAI, needsKey: false,
                      isLocal: true, keysURL: nil, note: nil, sharedSecret: nil, reportsStreamUsage: true),
        GatewayPreset(id: "lmstudio", name: "LM Studio", baseURL: "http://127.0.0.1:1234/v1", format: .openAI, needsKey: false,
                      isLocal: true, keysURL: nil, note: nil, sharedSecret: nil, reportsStreamUsage: false),
    ]

    public static func preset(_ id: String) -> GatewayPreset? { all.first { $0.id == id } }

    /// The default model to start with, for presets whose own list doesn't begin with a good
    /// one. OpenRouter lists its newest model first (whatever came out this week, often paid);
    /// its Auto router is a stable name that picks a capable model for each prompt.
    /// Google's list starts with speech models; its `-latest` alias follows its current Flash.
    public static let suggestedDefaults: [String: String] = ["openrouter": "openrouter/auto", "google": "gemini-flash-latest"]

    /// True for a Google model that can't chat (speech, embeddings, images, video, music), which
    /// Google lists with the rest.
    public static func isGoogleNonChatModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        return ["-tts", "embedding", "imagen", "veo-", "aqa", "native-audio", "lyria", "-image"].contains { lower.contains($0) }
    }
}

/// Limits the person sets for a provider, usually a little under the provider's own. A
/// request that would pass one goes to the next provider in its route instead.
public struct GatewayLimits: Codable, Equatable, Sendable {
    public var requestsPerMinute: Int?
    public var requestsPerDay: Int?
    public var tokensPerMinute: Int?
    public var tokensPerDay: Int?
    /// In US dollars; only counted for models with a price.
    public var dailyBudget: Double?
    public var monthlyBudget: Double?

    public init(requestsPerMinute: Int? = nil, requestsPerDay: Int? = nil, tokensPerMinute: Int? = nil, tokensPerDay: Int? = nil,
                dailyBudget: Double? = nil, monthlyBudget: Double? = nil) {
        self.requestsPerMinute = requestsPerMinute
        self.requestsPerDay = requestsPerDay
        self.tokensPerMinute = tokensPerMinute
        self.tokensPerDay = tokensPerDay
        self.dailyBudget = dailyBudget
        self.monthlyBudget = monthlyBudget
    }

    public var isEmpty: Bool { self == GatewayLimits() }
}

/// US dollars per million tokens.
public struct GatewayModelPrice: Codable, Equatable, Sendable {
    public var input: Double
    public var output: Double

    public init(input: Double, output: Double) {
        self.input = input
        self.output = output
    }

    public func cost(input inputTokens: Int, output outputTokens: Int) -> Double {
        (Double(inputTokens) * input + Double(outputTokens) * output) / 1_000_000
    }
}

/// One provider account the person added.
public struct GatewayProvider: Codable, Equatable, Sendable, Identifiable {
    /// Lower-case letters, digits and dashes; also the prefix in `provider/model` names.
    public var id: String
    /// The preset it came from, or "custom".
    public var preset: String
    public var name: String
    public var baseURL: String
    public var format: GatewayWireFormat
    public var enabled: Bool
    /// Model ids, from the provider's `GET /models` or typed in. The first is the default.
    public var models: [String]
    public var limits: GatewayLimits
    public var prices: [String: GatewayModelPrice]

    public init(id: String, preset: String = "custom", name: String, baseURL: String, format: GatewayWireFormat = .openAI,
                enabled: Bool = true, models: [String] = [], limits: GatewayLimits = GatewayLimits(),
                prices: [String: GatewayModelPrice] = [:]) {
        self.id = id
        self.preset = preset
        self.name = name
        self.baseURL = baseURL
        self.format = format
        self.enabled = enabled
        self.models = models
        self.limits = limits
        self.prices = prices
    }

    /// A provider from a preset, with its id.
    public init(preset: GatewayPreset, models: [String] = []) {
        self.init(id: preset.id, preset: preset.id, name: preset.name, baseURL: preset.baseURL, format: preset.format, models: models)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? "custom"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        baseURL = try c.decode(String.self, forKey: .baseURL)
        format = try c.decodeIfPresent(GatewayWireFormat.self, forKey: .format) ?? .openAI
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        limits = try c.decodeIfPresent(GatewayLimits.self, forKey: .limits) ?? GatewayLimits()
        prices = try c.decodeIfPresent([String: GatewayModelPrice].self, forKey: .prices) ?? [:]
    }

    public var presetInfo: GatewayPreset? { GatewayPresets.preset(preset) }

    /// Local servers (Ollama, LM Studio, anything on loopback) need no key.
    public var isLocal: Bool {
        if let presetInfo, presetInfo.id == preset, presetInfo.isLocal { return true }
        return GatewayConfig.isLoopback(URL(string: baseURL)?.host)
    }

    public var needsKey: Bool {
        if let presetInfo { return presetInfo.needsKey && !isLocal }
        return !isLocal
    }

    /// The Keychain secret holding this provider's key. Presets that SkyDock's agents also use
    /// share their key; everything else has its own.
    public var keySecret: String {
        if let shared = presetInfo?.sharedSecret, id == preset { return shared }
        return "gateway.\(id)"
    }

    public var reportsStreamUsage: Bool {
        presetInfo?.reportsStreamUsage ?? false
    }

    /// A 429 pauses only the model that got it, not the whole provider. OpenRouter stands in
    /// front of many companies and rate-limits its free models one by one, and Google limits
    /// each Gemini model on its own, so one busy model says nothing about the others: a route
    /// from Gemini Flash to Flash Lite still reaches Flash Lite.
    public var rateLimitsPerModel: Bool { preset == "openrouter" || preset == "google" }

    public func price(for model: String) -> GatewayModelPrice? { prices[model] }

    /// The model list after Refresh Models: the provider's list, with the current default kept
    /// first. Without a default yet, the preset's suggestion goes first when the provider lists
    /// it; otherwise the provider's own order stands.
    public func refreshedModels(_ fetched: [String]) -> [String] {
        var models = fetched
        let first = self.models.first ?? GatewayPresets.suggestedDefaults[preset]
        if let first, let index = models.firstIndex(of: first) {
            models.remove(at: index)
            models.insert(first, at: 0)
        }
        return models
    }
}

/// A target for a named route: a provider and one of its models.
public struct GatewayTarget: Codable, Equatable, Sendable {
    public var provider: String
    public var model: String

    public init(provider: String, model: String) {
        self.provider = provider
        self.model = model
    }
}

/// A named model (`skydock/<name>`): its targets are tried in order.
public struct GatewayRoute: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var targets: [GatewayTarget]

    public var id: String { name }

    public init(name: String, targets: [GatewayTarget]) {
        self.name = name
        self.targets = targets
    }
}

public struct GatewayConfigError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public struct GatewayConfig: Codable, Equatable, Sendable {
    public static let defaultPort = 4141
    /// Routes SkyDock suggests; `auto` and `local` work even when not defined.
    public static let suggestedRoutes = ["auto", "fast", "smart", "cheap", "local"]

    public var enabled: Bool
    public var port: Int
    public var providers: [GatewayProvider]
    public var routes: [GatewayRoute]
    /// Seconds to wait for a provider to start answering before trying the next one.
    public var firstByteTimeout: Double

    public init(enabled: Bool = false, port: Int = GatewayConfig.defaultPort, providers: [GatewayProvider] = [],
                routes: [GatewayRoute] = [], firstByteTimeout: Double = 60) {
        self.enabled = enabled
        self.port = port
        self.providers = providers
        self.routes = routes
        self.firstByteTimeout = firstByteTimeout
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? Self.defaultPort
        providers = try c.decodeIfPresent([GatewayProvider].self, forKey: .providers) ?? []
        routes = try c.decodeIfPresent([GatewayRoute].self, forKey: .routes) ?? []
        firstByteTimeout = try c.decodeIfPresent(Double.self, forKey: .firstByteTimeout) ?? 60
    }

    public func provider(_ id: String) -> GatewayProvider? { providers.first { $0.id == id } }

    public func route(_ name: String) -> GatewayRoute? { routes.first { $0.name == name } }

    static func isLoopback(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    static let idPattern = "^[a-z0-9][a-z0-9-]{0,31}$"
    static let routePattern = "^[a-z0-9][a-z0-9._-]{0,47}$"

    /// Checks the whole configuration and returns it tidied (trimmed names, no duplicate models).
    /// Keys go to remote providers only over HTTPS; plain HTTP is allowed for this Mac alone.
    public func validated() throws -> GatewayConfig {
        guard (1024...65535).contains(port) else { throw GatewayConfigError("The port must be between 1024 and 65535.") }
        guard firstByteTimeout >= 5, firstByteTimeout <= 600 else {
            throw GatewayConfigError("The wait for a provider must be between 5 and 600 seconds.")
        }
        var copy = self
        var seen = Set<String>()
        copy.providers = try providers.map { original in
            var p = original
            p.id = p.id.trimmingCharacters(in: .whitespaces)
            p.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
            p.baseURL = p.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            while p.baseURL.hasSuffix("/") { p.baseURL.removeLast() }
            guard p.id.range(of: Self.idPattern, options: .regularExpression) != nil else {
                throw GatewayConfigError("“\(p.id)” can't be a provider id: use lower-case letters, digits and dashes.")
            }
            guard seen.insert(p.id).inserted else { throw GatewayConfigError("Two providers are both called “\(p.id)”.") }
            if p.name.isEmpty { p.name = p.id }
            guard let url = URL(string: p.baseURL), let scheme = url.scheme?.lowercased(), url.host != nil,
                  url.user == nil, url.password == nil, url.query == nil else {
                throw GatewayConfigError("\(p.name)'s address isn't a valid URL.")
            }
            guard scheme == "https" || (scheme == "http" && Self.isLoopback(url.host)) else {
                throw GatewayConfigError("\(p.name)'s address must use https (plain http only for this Mac).")
            }
            var models: [String] = []
            for model in p.models.map({ $0.trimmingCharacters(in: .whitespaces) }) where !model.isEmpty && !models.contains(model) {
                guard model.count <= 200, !model.contains(where: { $0.isNewline }) else {
                    throw GatewayConfigError("\(p.name) has a model name SkyDock can't use.")
                }
                models.append(model)
            }
            p.models = models
            for value in [p.limits.requestsPerMinute, p.limits.requestsPerDay, p.limits.tokensPerMinute, p.limits.tokensPerDay]
            where (value ?? 1) < 1 {
                throw GatewayConfigError("\(p.name)'s limits must be at least 1, or left empty.")
            }
            for value in [p.limits.dailyBudget, p.limits.monthlyBudget] where (value ?? 1) <= 0 {
                throw GatewayConfigError("\(p.name)'s budgets must be more than 0, or left empty.")
            }
            for (model, price) in p.prices where price.input < 0 || price.output < 0 || model.isEmpty {
                throw GatewayConfigError("\(p.name) has a price SkyDock can't use.")
            }
            return p
        }
        var routeNames = Set<String>()
        copy.routes = try routes.map { original in
            var r = original
            r.name = r.name.trimmingCharacters(in: .whitespaces).lowercased()
            guard r.name.range(of: Self.routePattern, options: .regularExpression) != nil else {
                throw GatewayConfigError("“\(r.name)” can't be a route name: use lower-case letters, digits, dots and dashes.")
            }
            guard routeNames.insert(r.name).inserted else { throw GatewayConfigError("Two routes are both called “\(r.name)”.") }
            guard !r.targets.isEmpty else { throw GatewayConfigError("The route “\(r.name)” needs at least one model.") }
            for target in r.targets {
                guard seen.contains(target.provider) else {
                    throw GatewayConfigError("The route “\(r.name)” uses “\(target.provider)”, which isn't one of your providers.")
                }
                guard !target.model.trimmingCharacters(in: .whitespaces).isEmpty else {
                    throw GatewayConfigError("The route “\(r.name)” has a target without a model.")
                }
            }
            return r
        }
        return copy
    }
}
