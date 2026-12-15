import Foundation

/// Fills in an automation's prompt: `{{date}}`, `{{time}}`, `{{datetime}}`, `{{workspace}}`,
/// `{{project}}`, `{{automation}}`, `{{trigger}}`, `{{input}}` and `{{changed_files}}`.
///
/// One pass, left to right: values are never expanded again, so text that arrives from a
/// webhook or a changed file name can't add placeholders of its own. Unknown placeholders are
/// left as they are.
public enum PromptTemplate {
    public static func render(_ template: String, values: [String: String]) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            out += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "}}") else {
                out += rest[open.lowerBound...]
                return out
            }
            let key = after[..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            if let value = values[key] {
                out += value
            } else {
                out += rest[open.lowerBound..<close.upperBound]
            }
            rest = after[close.upperBound...]
        }
        out += rest
        return out
    }

    /// The standard values for a run that starts now.
    public static func standardValues(now: Date = Date(), workspace: String, automation: String, trigger: String,
                                      input: String? = nil, changedFiles: [String] = [],
                                      timeZone: TimeZone = .current) -> [String: String] {
        func format(_ pattern: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = pattern
            return formatter.string(from: now)
        }
        return [
            "date": format("yyyy-MM-dd"),
            "time": format("HH:mm"),
            "datetime": format("yyyy-MM-dd'T'HH:mm:ssxxx"),
            "workspace": workspace,
            "project": (workspace as NSString).lastPathComponent,
            "automation": automation,
            "trigger": trigger,
            "input": input ?? "",
            "changed_files": changedFiles.joined(separator: "\n"),
        ]
    }
}

/// Keeps file access that an agent asks SkyDock for (ACP `fs/read_text_file` and
/// `fs/write_text_file`) inside the chat's folder.
public enum WorkspacePolicy {
    /// The path with symbolic links resolved. For a file that doesn't exist yet, its nearest
    /// existing folder is resolved and the rest appended, so `new/../../etc` can't escape.
    public static func resolved(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        var existing = standardized
        var suffix: [String] = []
        let fm = FileManager.default
        while !existing.isEmpty, existing != "/", !fm.fileExists(atPath: existing) {
            suffix.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        var base = URL(fileURLWithPath: existing.isEmpty ? "/" : existing).resolvingSymlinksInPath().path
        for component in suffix {
            if component == ".." {
                base = (base as NSString).deletingLastPathComponent
            } else if component != "." {
                base = (base as NSString).appendingPathComponent(component)
            }
        }
        return base
    }

    /// True when `path` is `root` or inside it, after resolving links. Relative paths are refused.
    public static func contains(root: String, path: String) -> Bool {
        guard path.hasPrefix("/"), root.hasPrefix("/") else { return false }
        let resolvedRoot = resolved(root)
        let resolvedPath = resolved(path)
        if resolvedPath == resolvedRoot { return true }
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        return resolvedPath.hasPrefix(prefix)
    }

    /// A folder name safe for a worktree: letters, digits and dashes.
    public static func slug(_ text: String, limit: Int = 32) -> String {
        let lowered = text.lowercased()
        var out = ""
        var lastDash = false
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                out.unicodeScalars.append(scalar)
                lastDash = false
            } else if !lastDash, !out.isEmpty {
                out += "-"
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        let short = String(out.prefix(limit))
        return short.isEmpty ? "run" : short
    }
}
