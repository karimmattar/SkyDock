import Foundation

/// Parses the `skydock` command line: `--flag value`, `--flag=value`, `-f value`, boolean
/// flags, positional arguments, and everything after `--` passed through untouched.
///
/// Negative numbers (`-5`) are positional, not flags, so `skydock progress build -5` works.
/// A value flag at the very end without a value is treated as a boolean flag.
public struct CommandLineArguments: Equatable {
    public var positional: [String] = []
    public var options: [String: String] = [:]
    public var flags: Set<String> = []
    /// Everything after a bare `--`, e.g. the command for `skydock run -- npm test`.
    public var passthrough: [String] = []

    /// - Parameters:
    ///   - booleanFlags: names (without dashes) that never take a value.
    ///   - aliases: short names mapped to long ones, e.g. `["b": "body"]`.
    public init(_ args: [String], booleanFlags: Set<String> = [], aliases: [String: String] = [:]) {
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--" {
                passthrough = Array(args[(i + 1)...])
                break
            }
            if arg.hasPrefix("-") && arg.count > 1 && Double(arg) == nil {
                var name = arg.hasPrefix("--") ? String(arg.dropFirst(2)) : String(arg.dropFirst())
                var inlineValue: String?
                if let eq = name.firstIndex(of: "=") {
                    inlineValue = String(name[name.index(after: eq)...])
                    name = String(name[..<eq])
                }
                name = aliases[name] ?? name
                if booleanFlags.contains(name) {
                    flags.insert(name)
                } else if let inlineValue {
                    options[name] = inlineValue
                } else if i + 1 < args.count {
                    options[name] = args[i + 1]
                    i += 1
                } else {
                    flags.insert(name)
                }
            } else {
                positional.append(arg)
            }
            i += 1
        }
    }
}
