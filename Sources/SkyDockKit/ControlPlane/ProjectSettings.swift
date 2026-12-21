import Foundation

/// A folder agents work in, with what applies to every chat there: instructions the agent gets
/// with the first message, and the agent, model and permissions a new chat starts with.
public struct ProjectSettings: Codable, Equatable, Sendable {
    public var path: String
    public var instructions: String
    public var provider: AgentProvider?
    public var model: String?
    public var permissionMode: String?
    public var updatedAt: Date

    /// Instructions longer than this are cut (they go with every first message).
    public static let maxInstructions = 8_000

    public init(path: String, instructions: String = "", provider: AgentProvider? = nil, model: String? = nil,
                permissionMode: String? = nil, updatedAt: Date = Date()) {
        self.path = path
        self.instructions = instructions
        self.provider = provider
        self.model = model
        self.permissionMode = permissionMode
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey { case path, instructions, provider, model, permissionMode, updatedAt }

    /// Everything but the path may be left out (a client sends only what it sets).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        provider = try c.decodeIfPresent(String.self, forKey: .provider).flatMap(AgentProvider.init(loose:))
        model = try c.decodeIfPresent(String.self, forKey: .model)
        permissionMode = try c.decodeIfPresent(String.self, forKey: .permissionMode)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public var name: String { (path as NSString).lastPathComponent }

    /// Nothing set: the same as having no settings.
    public var isEmpty: Bool {
        cleanedInstructions.isEmpty && provider == nil && (model ?? "").isEmpty && (permissionMode ?? "").isEmpty
    }

    public var cleanedInstructions: String {
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > Self.maxInstructions ? String(trimmed.prefix(Self.maxInstructions)) : trimmed
    }

    /// What goes before the first message of a chat in this folder; nil without instructions.
    public var promptPreamble: String? {
        let text = cleanedInstructions
        guard !text.isEmpty else { return nil }
        return """
        (SkyDock: instructions for the \(name) project, from the person. Follow them in this chat.)

        \(text)

        (End of the project instructions.)
        """
    }

    /// The model and permissions for a new chat with `provider` here. Both belong to one agent
    /// (each agent names its models and modes its own way), so they apply only when the project
    /// names that agent; otherwise the agent's own defaults do.
    public func defaults(for provider: AgentProvider) -> (model: String?, permissionMode: String?) {
        guard self.provider == provider else { return (nil, nil) }
        func clean(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        return (clean(model), clean(permissionMode))
    }
}
