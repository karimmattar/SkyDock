import AppKit
import SkyDockKit

// SkyDock entry point.
//   SkyDock                              normal launch (menu-bar accessory app)
//   SkyDock --render-snapshots <dir>     render the island UI with demo data to PNGs (CI/visual audit)
//   SkyDock --render-showcase <dir>      the same plus every live activity, island scenes at 16:9
//                                        (images for the user guide and the demo video)
//   SkyDock --version                    print the version
//   SkyDock --list-ports                 print listening ports found natively and by lsof (diagnostics)
//   SkyDock --uninstall [--yes]          list what SkyDock left on this Mac; with --yes, remove it all
//                                        and move the app to the Trash (for scripts and device management)

let arguments = CommandLine.arguments

// Writing to the media bridge's pipe after it exits must never terminate the app.
signal(SIGPIPE, SIG_IGN)

if arguments.contains("--version") {
    print("SkyDock \(SkyDockInfo.version) (\(SkyDockInfo.build))")
    exit(0)
}

if arguments.contains("--list-ports") {
    let start = Date()
    let native = PortScanner.listeningPorts()
    let nativeTime = Date().timeIntervalSince(start)
    let lsofStart = Date()
    let lsof = LsofParser.parse(Shell.run("/usr/sbin/lsof", LsofParser.arguments, timeout: 8).stdout)
    let lsofTime = Date().timeIntervalSince(lsofStart)
    func describe(_ ports: [ListeningPort]) -> String {
        ports.map { "\($0.port) \($0.command) [\($0.address)] pid \($0.pid)" }.joined(separator: "\n")
    }
    print("native (\(Int(nativeTime * 1000)) ms):\n\(native.map(describe) ?? "unavailable")")
    print("lsof (\(Int(lsofTime * 1000)) ms):\n\(describe(lsof))")
    exit(0)
}

if arguments.contains("--uninstall") {
    exit(UninstallRunner.runFromCommandLine(confirmed: arguments.contains("--yes")))
}

if let index = arguments.firstIndex(where: { $0 == "--render-snapshots" || $0 == "--render-showcase" }) {
    let directory = arguments.count > index + 1 ? arguments[index + 1] : "snapshots"
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    SnapshotRenderer.run(outputDirectory: directory, showcase: arguments[index] == "--render-showcase")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
