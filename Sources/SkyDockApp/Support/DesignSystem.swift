import AppKit
import SwiftUI
import SkyDockKit

/// SkyDock's design tokens.
///
/// The look is AffectUI's "clean" style in native SwiftUI (`AffectUI.swift` has its colors and
/// controls); layout and behavior follow Apple's Human Interface Guidelines for macOS: the
/// system font's text styles (see `docs/DesignSystem.md`), a 4-point spacing grid, continuous
/// corners, and motion that respects Reduce Motion. Views use these names instead of literal
/// numbers, so the island, Settings and the tour stay consistent.
enum DS {
    /// Spacing on a 4-point grid.
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }

    /// Corner radii. Always used with `style: .continuous`, like Apple's own shapes.
    enum Radius {
        /// Thumbnails, swatches and small chips, and a block nested in a card with about 10 pt
        /// around it (card minus inset, so the corners are concentric).
        static let small: CGFloat = 6
        /// Buttons, fields and tab highlights.
        static let control: CGFloat = 8
        /// Cards in windows, and blocks inside an answer (code, tables, tool calls).
        static let group: CGFloat = 10
        /// Large cards in windows: settings, plans, requests, the message box.
        static let panel: CGFloat = 12
        /// Cards inside the open island: its bottom radius (28) minus the space around its
        /// content (`NotchViewModel.contentInset`, 12), so card corners are concentric with it.
        static let card: CGFloat = 16
    }

    /// Fixed sizes that keep controls comfortable to hit.
    enum Size {
        /// Smallest clickable area in the island (Apple's minimum for macOS controls is 20–28 pt).
        static let minHitTarget: CGFloat = 24
        /// Icon tiles in the Settings sidebar, as in System Settings.
        static let sidebarTile: CGFloat = 22
    }

    enum Motion {
        // AffectUI's curve: a quick start that settles gently, with no bounce.
        private static func ease(_ duration: Double) -> Animation { .timingCurve(0.22, 1, 0.36, 1, duration: duration) }

        static let hover = Animation.easeOut(duration: 0.14)
        static let press = Animation.easeOut(duration: 0.08)
        /// Something folds open, appears or is replaced.
        static let content = ease(0.38)
        /// A thumb or highlight slides to what you picked.
        static let glide = ease(0.32)
        static let selection = ease(0.32)
        /// A bar or ring moves to its new value.
        static let settle = ease(0.7)

        /// True when the user turned on Reduce Motion (System Settings → Accessibility → Display).
        static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

        /// How the island opens, closes and resizes. With Reduce Motion: a short cross-fade.
        static func island(_ style: AnimationStyle, reduceMotion: Bool = Motion.reduceMotion) -> Animation {
            if reduceMotion { return .easeInOut(duration: 0.18) }
            switch style {
            case .bouncy: return .spring(response: 0.42, dampingFraction: 0.72, blendDuration: 0)
            case .smooth: return .spring(response: 0.45, dampingFraction: 0.92, blendDuration: 0)
            case .snappy: return .spring(response: 0.28, dampingFraction: 0.86, blendDuration: 0)
            }
        }

        /// A transition that scales slightly as it fades, or only fades with Reduce Motion.
        static func appear(scale: CGFloat, reduceMotion: Bool) -> AnyTransition {
            reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: scale, anchor: .top))
        }
    }
}

// MARK: - Color

extension Color {
    init(rgb: (Double, Double, Double), opacity: Double = 1) {
        self.init(.sRGB, red: rgb.0, green: rgb.1, blue: rgb.2, opacity: opacity)
    }

    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }

    // Brand palette (Brand/README.md). Used where the brand appears: the tour, About, the icon.
    static let brandDaybreak = Color(hex: 0xA8E0FF)
    static let brandSky = Color(hex: 0x4BA3FF)
    static let brandDeepSky = Color(hex: 0x2C5BE6)
    static let brandDusk = Color(hex: 0x5B4CF5)
    static let brandInk = Color(hex: 0x0B1B3F)
    static let brandNightTop = Color(hex: 0x0A1024)
    static let brandNightBottom = Color(hex: 0x1A2A66)

    // The island is always dark, AffectUI's dark side on pure black. Text and fills are white at fixed opacities, stronger when
    // Increase Contrast is on, so hierarchy holds on any wallpaper.
    static let islandBackground = Color.black
    static let islandPrimary = Color.white
    static let islandSecondary = island(0.62, increased: 0.85)
    /// 0.55 keeps small text (timestamps, counts) above 4.5:1 on black and on cards.
    static let islandTertiary = island(0.55, increased: 0.72)
    static let islandCard = island(0.065, increased: 0.14)
    /// A hairline around cards. Pure black with dark-gray boxes reads as flat and muddy; a
    /// faint edge gives each card a shape, as on Apple's own dark widgets.
    static let islandCardEdge = island(0.09, increased: 0.28)
    static let islandCardHover = island(0.12, increased: 0.22)
    static let islandSeparator = island(0.10, increased: 0.30)
    static let islandFill = island(0.08, increased: 0.16)
    /// A pressed button or a held row: one step past hover.
    static let islandPressed = island(0.18, increased: 0.30)
    /// Outlines that must show on any color behind them: swatches, a drop zone's dashes.
    static let islandStroke = island(0.20, increased: 0.45)

    // Status, in AffectUI's tones for light and dark. They're kept for status alone, so they
    // always mean the same thing: green that something worked or is healthy, orange that it
    // needs you, red an error (and a destructive button).
    static let success = UITone.success.foreground
    static let warning = UITone.warning.foreground
    static let failure = UITone.danger.foreground

    static let claude = Color(.sRGB, red: 0.85, green: 0.47, blue: 0.34, opacity: 1)

    /// The color of a notification's style. Plain notices from your scripts and agents are
    /// SkyDock's own sky blue; the rest use the status colors.
    static func style(_ style: NotifyStyle) -> Color {
        switch style {
        case .info: return .brandSky
        case .success: return .success
        case .warning: return .warning
        case .error: return .failure
        }
    }

    private static func island(_ opacity: CGFloat, increased: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                || appearance.name == .accessibilityHighContrastDarkAqua
                || appearance.name == .accessibilityHighContrastVibrantDark
            return NSColor(white: 1, alpha: highContrast ? increased : opacity)
        })
    }
}

// MARK: - Part colors

/// SkyDock's parts don't have colors of their own: they're told apart by their symbol and name,
/// in ink. Color is left to what changes (a status, something running) and to what brings its own:
/// album art, app icons, an agent's mark.
extension FeatureArea {
    /// The part's symbol, tab and tile.
    var tint: Color { .uiInk }
}

extension DockTab {
    /// The part this tab shows.
    var area: FeatureArea {
        switch self {
        case .home: return .home
        case .shelf: return .shelf
        case .clipboard: return .clipboard
        case .dev: return .dev
        case .agents: return .agents
        case .timer: return .timers
        case .system: return .system
        case .actions: return .actions
        case .notes: return .notes
        case .mirror: return .mirror
        }
    }

    var tint: Color { area.tint }
}

extension PomodoroPhase {
    /// Focus runs in SkyDock's accent; a break is quiet ink.
    var tint: Color { self == .focus ? .uiAccent : .uiMuted }
}

// MARK: - Status in windows

/// A status message in a window (Settings, the Agents window, sheets): the symbol in its status
/// color, the words in quiet ink. Only an error's words take its color.
struct StatusNote: View {
    enum Kind {
        case info, success, warning, error

        var color: Color {
            switch self {
            case .info: return .uiFaint
            case .success: return .success
            case .warning: return .warning
            case .error: return .failure
            }
        }

        var symbol: String {
            switch self {
            case .info: return "info.circle"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "exclamationmark.octagon.fill"
            }
        }
    }

    let text: String
    var kind: Kind = .warning
    var symbol: String?

    var body: some View {
        Label {
            Text(text).foregroundStyle(kind == .error ? Color.failure : Color.uiMuted)
        } icon: {
            Image(systemName: symbol ?? kind.symbol).foregroundStyle(kind.color)
        }
    }
}

// MARK: - Window controls

extension View {
    /// Gives a window or sheet SkyDock's look: its canvas, its ink and its buttons (every button
    /// without a style of its own). Set it once on the root view.
    func uiWindow() -> some View {
        buttonStyle(UIButtonStyle())
            .tint(.uiAccent)
            .foregroundStyle(Color.uiInk)
            .background(Color.uiCanvas.ignoresSafeArea())
    }
}

extension View {
    /// A card in a window's content, such as the Agents window's plans, steps, requests, errors
    /// and notes: a solid surface with a hairline and a soft lift. A status `tone` colors the edge
    /// and washes the surface, for a request waiting on you or an error. Blocks inside an
    /// answer's text (code, tables) pass `DS.Radius.group`; anything nested in a card uses
    /// `DS.Radius.small`.
    func contentCard(tone: UITone? = nil, radius: CGFloat = DS.Radius.panel,
                     padding: CGFloat = DS.Space.m) -> some View {
        let shape = RoundedRectangle.continuous(radius)
        return self
            .padding(padding)
            .background(shape.fill(tone?.background.opacity(0.55) ?? .clear))
            .clipShape(shape)
            .uiCard(radius: radius, edge: tone?.foreground.opacity(0.35) ?? .uiEdge)
    }
}

/// A sheet's bottom row, laid out as the system lays out its own sheets: the buttons on the
/// right, the main action last.
/// Anything that belongs on the left, such as a short note, goes in `leading`.
struct SheetButtons<Leading: View, Content: View>: View {
    let leading: Leading
    let content: Content

    init(@ViewBuilder leading: () -> Leading, @ViewBuilder content: () -> Content) {
        self.leading = leading()
        self.content = content()
    }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            leading
            Spacer(minLength: DS.Space.s)
            content
        }
        .sheetButtonSize()
        .padding(.horizontal, DS.Space.xl)
        .padding(.vertical, DS.Space.m + 2)
        .background(Color.uiSurface)
        .overlay(alignment: .top) { UIHairline() }
    }
}

/// The hairline between a window's regions.
struct UIHairline: View {
    var vertical = false

    var body: some View {
        Rectangle().fill(Color.uiLine)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .accessibilityHidden(true)
    }
}

extension View {
    /// The size of a sheet's main buttons. For a sheet's own bottom row where `SheetButtons`
    /// doesn't fit.
    func sheetButtonSize() -> some View { controlSize(.large) }
}

extension SheetButtons where Leading == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(leading: { EmptyView() }, content: content)
    }
}

/// A box for a paragraph or more of text in a window (a prompt, a note, instructions): a
/// surface with a hairline that gets firmer while you type, and a placeholder. The same look as
/// the chat's message box and as a one-line `UITextField`.
struct TextArea: View {
    @Binding var text: String
    var prompt: String = ""
    var font: Font = .body
    var minHeight: CGFloat = 76
    var maxHeight: CGFloat?
    @FocusState private var focused: Bool

    /// NSTextView's line fragment padding, so the placeholder lines up with typed text.
    private static let textInset: CGFloat = 5

    var body: some View {
        TextEditor(text: $text)
            .font(font)
            .scrollContentBackground(.hidden)
            .focused($focused)
            .padding(.horizontal, DS.Space.xs)
            .padding(.vertical, DS.Space.s)
            .background(alignment: .topLeading) {
                if text.isEmpty, !prompt.isEmpty {
                    Text(prompt)
                        .font(font)
                        .foregroundStyle(Color.uiPlaceholder)
                        .padding(.horizontal, DS.Space.xs + Self.textInset)
                        .padding(.vertical, DS.Space.s)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: minHeight, maxHeight: maxHeight)
            .uiCard(radius: DS.Radius.control, edge: focused ? .uiEdgeFocus : .uiEdge)
            .animation(DS.Motion.hover, value: focused)
            .accessibilityLabel(prompt)
    }
}

// MARK: - Shapes

extension RoundedRectangle {
    /// A continuous-corner rounded rectangle, the shape Apple uses for controls and cards.
    static func continuous(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}

// MARK: - Liquid Glass

/// Liquid Glass is Apple's material for controls and navigation from macOS 26 on. Following
/// Apple's guidance it stays on navigation: the sidebars, toolbars and bars the system draws.
/// Buttons, cards and panels are SkyDock's own solid surfaces, and the island stays black so it
/// reads as part of the notch. Standard controls (sidebars, toolbars,
/// switches, menus, sheets) adopt it on their own when SkyDock is built with the macOS 26 SDK.
///
/// Every helper checks twice: `#if compiler(>=6.2)` so a toolchain without the macOS 26 SDK
/// still builds SkyDock, and `#available` so macOS 13–15 keep the look they had before.
/// The system adapts glass to Reduce Transparency and Increase Contrast by itself.
enum LiquidGlass {
    /// Set by SnapshotRenderer, never in normal use. The window server draws glass, so
    /// offscreen renders can't capture it; the User Guide's pictures show the classic look.
    static var isSuppressed = false

    /// True when the system draws macOS 26's design: on macOS 26 and later, in a build made
    /// with the macOS 26 SDK. Stays true while snapshots suppress the glass effects.
    static var isActive: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }
}

extension View {
    /// Pins `bar` to the bottom edge. On macOS 26 content scrolls under it and fades out (the
    /// system's scroll edge effect); before, a hairline separates the two.
    @ViewBuilder func bottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        let content = bar()
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !LiquidGlass.isSuppressed {
            safeAreaBar(edge: .bottom, spacing: 0) { content }
        } else {
            separatedBottomBar(content)
        }
        #else
        separatedBottomBar(content)
        #endif
    }

    private func separatedBottomBar<Bar: View>(_ bar: Bar) -> some View {
        VStack(spacing: 0) {
            self
            UIHairline()
            bar
        }
    }

    /// A panel that floats over other apps (the Command Bar, Quick Ask): one solid surface with a
    /// hairline edge. The panel's window draws its shadow.
    func floatingPanel(radius: CGFloat) -> some View {
        let shape = RoundedRectangle.continuous(radius)
        return background(Color.uiSurface).clipShape(shape)
            .overlay(shape.strokeBorder(Color.uiEdgeStrong, lineWidth: 1).allowsHitTesting(false))
    }
}
