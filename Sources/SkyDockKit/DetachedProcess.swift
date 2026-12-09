import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Starts a process that outlives the app: it runs in its own session (so nothing that ends
/// the app's process group reaches it), with standard input and output on /dev/null and,
/// on macOS, none of the app's other open files.
public enum DetachedProcess {
    public struct SpawnError: Error, CustomStringConvertible {
        public let code: Int32
        public var description: String { "Couldn't start the cleanup process (\(String(cString: strerror(code))))" }
    }

    #if canImport(Darwin)
    private static let flags: Int16 = 0x0400 /* POSIX_SPAWN_SETSID */ | 0x4000 /* POSIX_SPAWN_CLOEXEC_DEFAULT */
    #else
    private static let flags: Int16 = 0x80 /* POSIX_SPAWN_SETSID */
    #endif

    /// Spawns `arguments[0]` (an absolute path) with the remaining arguments. Returns its pid.
    @discardableResult
    public static func spawn(_ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Int32 {
        precondition(!arguments.isEmpty && arguments[0].hasPrefix("/"), "spawn needs an absolute executable path")

        #if canImport(Darwin)
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        #else
        var attributes = posix_spawnattr_t()
        var actions = posix_spawn_file_actions_t()
        #endif
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }

        posix_spawnattr_setflags(&attributes, flags)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, arguments[0], &actions, &attributes, argv, envp)
        guard status == 0 else { throw SpawnError(code: status) }
        return pid
    }
}
