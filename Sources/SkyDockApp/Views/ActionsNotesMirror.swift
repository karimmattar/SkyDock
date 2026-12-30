import AppKit
import AVFoundation
import SwiftUI
import SkyDockKit

// MARK: - Quick actions

struct ActionsTab: View {
    @ObservedObject var quickActions: QuickActionsService
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var services: AppServices

    /// Up to this many actions share one row of tall tiles that fill the island; more scroll
    /// in a grid of shorter tiles.
    private static let columns = 5

    var body: some View {
        VStack(spacing: 10) {
            SystemToolsRow()
            quickActionsGrid
        }
    }

    @ViewBuilder
    private var quickActionsGrid: some View {
        let actions = settings.prefs.quickActions
        if actions.isEmpty {
            EmptyStateView(symbol: "bolt", title: "No quick actions",
                           message: "Add apps, folders, URLs, shell commands or Shortcuts to launch from the notch.",
                           actionTitle: "Add Actions…") { services.openSettings(feature: .actions) }
        } else if actions.count <= Self.columns {
            HStack(spacing: 8) {
                ForEach(actions) { tile(for: $0) }
            }
            .frame(maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: Self.columns), spacing: 8) {
                    ForEach(actions) { tile(for: $0).frame(height: 84) }
                }
            }
            .scrollBounceDisabled()
            .scrollEdgeFade()
        }
    }

    private func tile(for action: QuickAction) -> some View {
        QuickActionTile(action: action, running: quickActions.running.contains(action.id)) {
            quickActions.perform(action)
        }
    }
}

/// Built-in tools: screen text, QR codes, color picker and system toggles, one click each.
struct SystemToolsRow: View {
    @EnvironmentObject var services: AppServices
    @EnvironmentObject var settings: SettingsStore

    private struct Tool: Identifiable {
        let id: String
        let symbol: String
        let title: String
        /// Screen tools need the island out of the way first.
        var collapsesIsland = false
        let run: (AppServices) -> Void
    }

    private static let tools: [Tool] = [
        Tool(id: "text", symbol: "text.viewfinder", title: "Copy Text from Screen", collapsesIsland: true) { $0.systemActions.readFromScreen(.text) },
        Tool(id: "qr", symbol: "qrcode.viewfinder", title: "Scan QR Code on Screen", collapsesIsland: true) { $0.systemActions.readFromScreen(.qrCode) },
        Tool(id: "color", symbol: "eyedropper.halffull", title: "Pick a Color", collapsesIsland: true) { $0.systemActions.pickColor() },
        Tool(id: "lock", symbol: "lock.fill", title: "Lock Screen", collapsesIsland: true) { $0.systemActions.lockScreen() },
        Tool(id: "sleep", symbol: "moon.zzz.fill", title: "Sleep Displays", collapsesIsland: true) { $0.systemActions.sleepDisplays() },
        Tool(id: "dark", symbol: "circle.lefthalf.filled", title: "Toggle Dark Mode") { $0.systemActions.toggleDarkMode() },
        Tool(id: "eject", symbol: "eject.fill", title: "Eject All Disks") { $0.systemActions.ejectAll() },
        Tool(id: "mic", symbol: "mic.slash.fill", title: "Mute or Unmute the Microphone") { $0.systemActions.toggleMicrophone() },
    ]

    var body: some View {
        // The same buttons as the tab bar.
        let metrics = DockBarMetrics(diameter: DockBarMetrics.maxDiameter)
        HStack(spacing: DockBarMetrics.gap) {
            ForEach(Self.tools) { tool in
                IconButton(symbol: tool.symbol, size: metrics.symbolSize, help: tool.title, cornerRadius: metrics.radius) {
                    if tool.collapsesIsland {
                        services.dock.collapse()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { tool.run(services) }
                    } else {
                        tool.run(services)
                    }
                }
                .frame(width: metrics.diameter, height: metrics.diameter)
                .islandCard(cornerRadius: metrics.radius)
                .accessibilityLabel(tool.title)
            }
            Spacer(minLength: 4)
            PillButton(title: settings.prefs.commandBarHotkeyEnabled ? "Command Bar \(settings.prefs.commandBarHotkey.displayString)" : "Command Bar",
                       symbol: "magnifyingglass") {
                services.showCommandBar()
            }
            .help("Search apps, actions and clipboard from anywhere")
            IconButton(symbol: "slider.horizontal.3", size: metrics.symbolSize, help: "Edit quick actions in Settings", cornerRadius: metrics.radius) {
                services.openSettings(feature: .actions)
            }
        }
    }
}

struct QuickActionTile: View {
    let action: QuickAction
    let running: Bool
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: perform) {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle.continuous(11)
                        .fill(hovering ? Color.islandCardHover : .islandFill)
                        .overlay(RoundedRectangle.continuous(11).strokeBorder(Color.islandCardEdge, lineWidth: 1))
                        .frame(width: 40, height: 40)
                    if running {
                        SpinnerView(color: NSColor(.brandSky)).frame(width: 18, height: 18)
                    } else {
                        Image(systemName: NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) == nil ? "bolt.fill" : action.symbol)
                            .font(.title3.weight(.medium))
                            .foregroundStyle(Color.islandPrimary)
                    }
                }
                Text(action.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.islandPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .islandCard(highlighted: hovering)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(running)
        .onHover { hovering = $0 }
        .help("\(action.kind.title): \(action.value)")
        .accessibilityLabel(action.title)
    }
}

// MARK: - Notes

struct NotesTab: View {
    @ObservedObject var notes: NotesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: $notes.text)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(Color.islandPrimary)
                .scrollContentBackground(.hidden)
                .padding(8)
                .islandCard()
                .overlay(alignment: .topLeading) {
                    if notes.text.isEmpty {
                        Text("Scratchpad — jot down commands, snippets, TODOs. Saved automatically.")
                            .font(.callout)
                            .foregroundStyle(Color.islandTertiary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
            HStack(spacing: 8) {
                Text("\(notes.text.count) characters · \(notes.text.split(whereSeparator: \.isNewline).count) lines")
                    .font(.caption)
                    .foregroundStyle(Color.islandTertiary)
                Spacer()
                PillButton(title: "Copy", symbol: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(notes.text, forType: .string)
                }
                PillButton(title: "Open File", symbol: "doc.text") {
                    notes.saveNow()
                    NSWorkspace.shared.open(AppPaths.file("notes.md"))
                }
            }
        }
    }
}

// MARK: - Mirror

struct MirrorTab: View {
    @ObservedObject var camera: CameraService

    var body: some View {
        Group {
            if camera.unavailable {
                EmptyStateView(symbol: "video.slash", title: "No camera available")
            } else if !camera.authorized && AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                EmptyStateView(symbol: "video.slash", title: "Camera access is off",
                               message: "Allow SkyDock to use the camera to check how you look before a call.",
                               actionTitle: "Open Privacy Settings") {
                    if let url = PermissionKind.camera.settingsURL { NSWorkspace.shared.open(url) }
                }
            } else {
                CameraPreview(session: camera.session)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        if !camera.running {
                            Text("Starting camera…")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color.islandSecondary)
                                .padding(10)
                        }
                    }
                    .frame(maxWidth: 380)
                    .frame(maxWidth: .infinity)
            }
        }
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> CameraPreviewNSView {
        CameraPreviewNSView(session: session)
    }

    func updateNSView(_ view: CameraPreviewNSView, context: Context) {}
}

final class CameraPreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        previewLayer.videoGravity = .resizeAspectFill
        // Mirror like a real mirror (the connection may not exist yet, so flip the layer).
        previewLayer.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()
    }
}
