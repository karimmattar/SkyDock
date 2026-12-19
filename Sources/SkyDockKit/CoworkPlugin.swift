import Foundation

/// A small Claude plugin that lets SkyDock follow Claude's Cowork tasks.
///
/// Cowork ignores the hooks in `~/.claude/settings.json` and runs hooks only from plugins, on the
/// Mac itself rather than in the task's virtual machine. SkyDock can't install a plugin in
/// Claude: it writes this one as a zip, and the person uploads it once in Claude under
/// Customize → Plugins. Claude keeps it on their account, so it also reaches Claude Code as a
/// synced plugin; events from both report the same session as Claude Code's own hook, so they
/// merge in the notch.
public enum CoworkPlugin {
    /// The plugin's permanent name in Claude.
    public static let name = "skydock-notch"

    /// No `PreToolUse` or `PermissionRequest`: on a Mac without SkyDock (or on Windows, where the
    /// plugin also syncs) a failing hook there could hold up tool calls. `PostToolUse` shows the
    /// tool once it has run, and `Notification` covers waiting for the person.
    public static let events = ["SessionStart", "UserPromptSubmit", "PostToolUse", "Notification", "Stop", "SessionEnd"]

    /// Where SkyDock usually is, tried when the copy that made the plugin has moved.
    public static let standardCLIPath = "/Applications/SkyDock.app/Contents/Helpers/skydock"

    /// The hook's shell command: the `skydock` that made the plugin, else the usual app, else one
    /// on PATH, else nothing at all (exit 0, so Claude carries on as if there were no hook).
    public static func hookCommand(cliPath: String) -> String {
        let first = Format.shellQuoted(cliPath)
        let second = Format.shellQuoted(standardCLIPath)
        return "p=\(first); [ -x \"$p\" ] || p=\(second); [ -x \"$p\" ] || p=\"$(command -v skydock)\" || exit 0; "
            + "exec \"$p\" \(HookInstaller.marker) claude"
    }

    /// The plugin's files, by path inside the plugin folder.
    public static func files(cliPath: String, version: String = SkyDockInfo.version) -> [(path: String, contents: String)] {
        let manifest: JSONValue = .object([
            (key: "name", value: .string(name)),
            (key: "displayName", value: .string("SkyDock")),
            (key: "version", value: .string(version)),
            (key: "description", value: .string(
                "Shows in SkyDock's notch when a Cowork task is working, needs you or finishes. Needs SkyDock on this Mac; does nothing without it.")),
            (key: "author", value: .object([(key: "name", value: .string("SkyDock"))])),
            (key: "license", value: .string("MIT")),
        ])
        let command = hookCommand(cliPath: cliPath)
        let hooks: JSONValue = .object([
            (key: "hooks", value: .object(events.map { event in
                (key: event, value: .array([.object([
                    (key: "hooks", value: .array([.object([
                        (key: "type", value: .string("command")),
                        (key: "command", value: .string(command)),
                        (key: "timeout", value: .number("5")),
                    ])])),
                ])]))
            })),
        ])
        let readme = """
        # SkyDock for Claude

        Shows Claude's Cowork tasks in SkyDock's notch on your Mac: a spinner while a task works,
        a yellow banner when it needs you, and a green one when it finishes.

        ## How it works

        Each hook runs the `skydock` command on this Mac, which passes the event to the SkyDock app
        over its local socket. It finishes within 2 seconds and never holds up Claude. Without
        SkyDock on the Mac, the hook does nothing.

        ## Data

        Nothing leaves your Mac. The events stay between Claude and SkyDock, on this computer.

        To stop, uninstall the plugin in Claude under Customize, Plugins.

        """
        return [
            (".claude-plugin/plugin.json", JSONFormatter.string(from: manifest) + "\n"),
            ("hooks/hooks.json", JSONFormatter.string(from: hooks) + "\n"),
            ("README.md", readme),
        ]
    }

    /// Claude's page for adding a plugin from a file.
    public static let uploadPage = "https://claude.ai/customize/plugins"
}
