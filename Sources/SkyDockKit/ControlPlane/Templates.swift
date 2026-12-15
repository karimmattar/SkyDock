import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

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
    /// The path with symbolic links resolved, component by component, like `realpath(3)` but
    /// for paths that don't fully exist yet: missing parts are appended as they are, `..`
    /// goes to the resolved parent, and a link is followed even when its target is missing
    /// (a dangling link inside the folder that points outside it resolves to the outside).
    public static func resolved(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        var pending = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var parts: [String] = []
        var hops = 0
        while !pending.isEmpty {
            let component = pending.removeFirst()
            if component == "." { continue }
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            let candidate = "/" + (parts + [component]).joined(separator: "/")
            if let target = linkTarget(candidate) {
                hops += 1
                guard hops <= 40 else { return candidate }   // a loop: give up on resolving it
                let targetParts = target.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                if target.hasPrefix("/") { parts.removeAll() }
                pending = targetParts + pending
            } else {
                parts.append(component)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Where the symbolic link at `path` points, or nil when `path` isn't a link.
    static func linkTarget(_ path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = readlink(path, &buffer, buffer.count - 1)
        guard count > 0 else { return nil }
        buffer[count] = 0
        return String(cString: buffer)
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
