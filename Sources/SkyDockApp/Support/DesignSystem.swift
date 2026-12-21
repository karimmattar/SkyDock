import AppKit
import SwiftUI
import SkyDockKit

/// SkyDock's design tokens.
///
/// The values follow Apple's Human Interface Guidelines for macOS: the system font's text
/// styles (see `docs/DesignSystem.md`), a 4-point spacing grid, continuous corners, system
/// colors for status, and motion that respects Reduce Motion. Views use these names instead
/// of literal numbers, so the island, Settings and the tour stay consistent.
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
        /// Grouped rows in Settings (as in System Settings).
        static let group: CGFloat = 10
        /// Cards inside the open island: its bottom radius (28) minus the space around its
        /// content (`NotchViewModel.contentInset`, 12), so card corners are concentric with it.
        /// Cards in the Agents window use it too (plans, steps, requests, code, notes), the same
        /// radius as its message box and your messages.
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
        static let hover = Animation.easeOut(duration: 0.12)
        static let press = Animation.easeOut(duration: 0.08)
        static let content = Animation.easeInOut(duration: 0.2)
        static let selection = Animation.spring(response: 0.3, dampingFraction: 0.86)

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

    // The island is always dark. Text and fills are white at fixed opacities, stronger when
    // Increase Contrast is on, so hierarchy holds on any wallpaper.
    static let islandBackground = Color.black
    static let islandPrimary = Color.white
    static let islandSecondary = island(0.62, increased: 0.85)
    /// 0.55 keeps small text (timestamps, counts) above 4.5:1 on black and on cards.
    static let islandTertiary = island(0.55, increased: 0.72)
    static let islandCard = island(0.07, increased: 0.14)
    /// A hairline around cards. Pure black with dark-gray boxes reads as flat and muddy; a
    /// faint edge gives each card a shape, as on Apple's own dark widgets.
    static let islandCardEdge = island(0.07, increased: 0.28)
    static let islandCardHover = island(0.12, increased: 0.22)
    static let islandSeparator = island(0.10, increased: 0.30)
    static let islandFill = island(0.08, increased: 0.16)
    /// A pressed button or a held row: one step past hover.
    static let islandPressed = island(0.18, increased: 0.30)
    /// Outlines that must show on any color behind them: swatches, a drop zone's dashes.
    static let islandStroke = island(0.20, increased: 0.45)

    // Status: Apple's system colors, which adapt to light and dark appearance. They're kept
    // for status alone, so they always mean the same thing: green that something worked or is
    // healthy, yellow a warning, red an error (and, as Apple recommends, a destructive button).
    // No part of SkyDock uses them as its own color.
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemYellow)
    static let failure = Color(nsColor: .systemRed)

    /// Home's pink. Apple's own pink is so close to red on the black island that it reads as
    /// an error, so this one leans toward magenta.
    static let rose = partColor(dark: 0xFF66B8, light: 0xE6338F)
    /// AI agents' violet, between indigo and purple.
    static let violet = partColor(dark: 0xB077FF, light: 0x8B4FEA)
    static let claude = Color(.sRGB, red: 0.85, green: 0.47, blue: 0.34, opacity: 1)

    /// The color of a notification's style. Plain notices from your scripts and agents are
    /// SkyDock's own sky blue; the rest use the system's status colors.
    static func style(_ style: NotifyStyle) -> Color {
        switch style {
        case .info: return .brandSky
        case .success: return .success
        case .warning: return .warning
        case .error: return .failure
        }
    }

    /// A color with a light and a dark version, like Apple's system colors. With Increase
    /// Contrast it moves a little further from the background: darker in light mode, lighter
    /// in dark mode.
    private static func partColor(dark: UInt32, light: UInt32) -> Color {
        func rgb(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let color = rgb(isDark ? dark : light)
            guard NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast else { return color }
            return color.blended(withFraction: 0.15, of: isDark ? .white : .black) ?? color
        })
    }

    private static func island(_ opacity: CGFloat, increased: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                || appearance.name == .accessibilityHighContrastDarkAqua
                || appearance.name == .accessibilityHighContrastVibrantDark
            return NSColor(white: 1, alpha: highContrast ? increased : opacity)
        })
    }

    /// The label color for text drawn on a soft fill of its own color, as in a prominent
    /// `PillButton`: `tint`, moved toward white only as far as it takes to keep 4.5:1 (WCAG
    /// AA) against `fillOpacity` of `tint` over a highlighted card. Light, bright tints such
    /// as yellow and mint stay as they are; dark ones such as indigo and blue get lighter.
    static func legibleLabel(on tint: Color, fillOpacity: CGFloat) -> Color {
        let base = NSColor(tint)
        return Color(nsColor: NSColor(name: nil) { appearance in
            var resolved = base
            appearance.performAsCurrentDrawingAppearance {
                resolved = base.usingColorSpace(.sRGB) ?? base
            }
            return WCAG.lift(resolved, toContrast: 4.5, onFill: fillOpacity, over: 0.12)
        })
    }
}

/// WCAG 2.1 contrast arithmetic for colors the island draws over its black background.
enum WCAG {
    /// Relative luminance of an sRGB color.
    static func luminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }

    static func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `color`, blended toward white in steps until it reaches `ratio` against a fill of
    /// `fillOpacity` of `color` laid over `surface` white on black.
    static func lift(_ color: NSColor, toContrast ratio: CGFloat, onFill fillOpacity: CGFloat,
                     over surface: CGFloat) -> NSColor {
        guard let c = color.usingColorSpace(.sRGB) else { return color }
        func mix(_ v: CGFloat) -> CGFloat { v * fillOpacity + surface * (1 - fillOpacity) }
        let fill = NSColor(srgbRed: mix(c.redComponent), green: mix(c.greenComponent),
                           blue: mix(c.blueComponent), alpha: 1)
        var fraction: CGFloat = 0
        var label = c
        while contrast(label, fill) < ratio, fraction < 1 {
            fraction = min(fraction + 0.05, 1)
            label = c.blended(withFraction: fraction, of: .white)?.usingColorSpace(.sRGB) ?? .white
        }
        return label.withAlphaComponent(c.alphaComponent)
    }
}

// MARK: - Part colors

/// Every part of SkyDock has its own color, built in rather than chosen in Settings, in the
/// spirit of the System Settings sidebar. A part uses it everywhere it appears: its tile in
/// Settings and the tour, its tab in the island, its buttons and progress, and its live
/// activities and alerts, so you can tell at a glance what something is about. They're
/// Apple's system colors where one fits (plus `rose` and `violet`), stay legible on the black
/// island and follow Increase Contrast. Red, yellow and green are left to status, and a
/// feature that lives in a tab takes that tab's color (Battery in System, Keep Awake in Dev).
///
/// Standard windows (Settings, the tour) leave their controls to the accent color chosen in
/// System Settings, as Apple recommends.
extension FeatureArea {
    var tint: Color {
        switch self {
        case .home: return .rose
        case .shelf: return .blue
        case .clipboard: return .teal
        case .timers: return .orange
        case .actions: return .cyan
        case .notes: return .brown
        case .dev: return .mint
        case .agents: return .violet
        case .system, .battery: return .purple
        case .mirror: return .indigo
        case .levels: return .brandSky
        }
    }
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

    /// The tab's built-in color: its part's color.
    var tint: Color { area.tint }
}

extension PomodoroPhase {
    /// Focus in the Timer's orange; breaks in a calm sky blue (green is kept for success).
    var tint: Color { self == .focus ? DockTab.timer.tint : .brandSky }
}

// MARK: - Status in windows

/// A status message in a window (Settings, the Agents window, sheets): the symbol in its status
/// color, the words in a color that reads on any background. Yellow text is hard to read on
/// white, so a warning keeps its words secondary; an error's words are red, which reads in
/// Light and Dark Mode.
struct StatusNote: View {
    enum Kind {
        case info, success, warning, error

        var color: Color {
            switch self {
            case .info: return .secondary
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
            Text(text).foregroundStyle(kind == .error ? Color.failure : Color.secondary)
        } icon: {
            Image(systemName: symbol ?? kind.symbol).foregroundStyle(kind.color)
        }
    }
}

// MARK: - Window controls

extension View {
    /// Gives every bordered button inside (sheets included) macOS 26's capsule shape, the shape
    /// of Liquid Glass's own controls, so a window's buttons match its toolbar and the glass
    /// buttons in its bars. macOS 13–15 keep their rounded bezel. Set it once on a window's or a
    /// sheet's root view.
    @ViewBuilder func capsuleButtons() -> some View {
        if #available(macOS 14.0, *), LiquidGlass.isActive {
            buttonBorderShape(.capsule)
        } else {
            self
        }
    }
}

extension View {
    /// A card in a window's content, such as the Agents window's plans, steps, requests, errors
    /// and notes: the system's section fill and separator (both follow Increase Contrast) with
    /// continuous corners. A status `tint` colors the fill and edge instead, for a request
    /// waiting on you or an error. Blocks inside an answer's text (code, tables) pass
    /// `DS.Radius.group`; anything nested in a card uses `DS.Radius.small`.
    func contentCard(tint: Color? = nil, radius: CGFloat = DS.Radius.card,
                     padding: CGFloat = DS.Space.m) -> some View {
        let shape = RoundedRectangle.continuous(radius)
        return self
            .padding(padding)
            .background(shape.fill(tint.map { $0.opacity(0.1) } ?? Color.groupFill))
            .overlay(shape.strokeBorder(tint.map { $0.opacity(0.45) } ?? Color(nsColor: .separatorColor)))
            .clipShape(shape)
    }
}

/// A sheet's bottom row, laid out as the system lays out its own sheets: the buttons on the
/// right, the main action last. On macOS 26 they're large capsules, like the system's dialogs.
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
        .padding(.vertical, DS.Space.l)
    }
}

extension View {
    /// The size of a sheet's main buttons: large on macOS 26, like the system's dialogs. For a
    /// sheet's own bottom row where `SheetButtons` doesn't fit.
    func sheetButtonSize() -> some View {
        controlSize(LiquidGlass.isActive ? .large : .regular)
    }
}

extension SheetButtons where Leading == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(leading: { EmptyView() }, content: content)
    }
}

/// A box for a paragraph or more of text in a window (a prompt, a note, instructions): a
/// rounded text-background box with a hairline that turns to the accent color while you type,
/// and a placeholder. The same look as the chat's message box, without its glass, because it
/// sits in content rather than floating over it.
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
        let shape = RoundedRectangle.continuous(DS.Radius.group)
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
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, DS.Space.xs + Self.textInset)
                        .padding(.vertical, DS.Space.s)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: minHeight, maxHeight: maxHeight)
            .background(shape.fill(Color(nsColor: .textBackgroundColor)))
            .overlay(shape.strokeBorder(focused ? Color.accentColor.opacity(0.7) : Color(nsColor: .separatorColor),
                                        lineWidth: focused ? 2 : 1))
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
/// Apple's guidance, SkyDock puts it only on the layer that floats above content: bars,
/// their buttons and the Command Bar. Content keeps standard backgrounds, and the island
/// stays black so it reads as part of the notch. Standard controls (sidebars, toolbars,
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

extension Color {
    /// Background for a group of rows drawn by SkyDock itself (the tour), matching the
    /// system's grouped sections: a faint fill on macOS 26's lighter windows, the white
    /// control background on macOS 13–15.
    static var groupFill: Color {
        if #available(macOS 14.0, *), LiquidGlass.isActive { return Color(nsColor: .quaternarySystemFill) }
        return Color(nsColor: .controlBackgroundColor)
    }
}

extension View {
    /// The main action in a bar: accent-tinted glass on macOS 26, bordered prominent before.
    @ViewBuilder func prominentGlassButtonStyle() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !LiquidGlass.isSuppressed {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
        #else
        buttonStyle(.borderedProminent)
        #endif
    }

    /// Other actions in a bar: clear glass on macOS 26, bordered before.
    @ViewBuilder func glassButtonStyle() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !LiquidGlass.isSuppressed {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
        #else
        buttonStyle(.bordered)
        #endif
    }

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
            Divider()
            bar
        }
    }

    /// A floating surface such as the Command Bar: regular Liquid Glass on macOS 26, or
    /// `fallback` clipped to `shape` with a hairline edge before. With Reduce Transparency
    /// it's the opaque window background instead, so nothing behind shows through the text.
    func glassSurface<S: InsettableShape, Fallback: View>(in shape: S,
                                                          @ViewBuilder fallback: () -> Fallback) -> some View {
        modifier(GlassSurface(shape: shape, fallback: fallback()))
    }
}

private struct GlassSurface<S: InsettableShape, Fallback: View>: ViewModifier {
    let shape: S
    let fallback: Fallback
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            framed(content.background(Color(nsColor: .windowBackgroundColor)))
        } else {
            glass(content)
        }
    }

    @ViewBuilder private func glass(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !LiquidGlass.isSuppressed {
            content.glassEffect(.regular, in: shape)
        } else {
            framed(content.background(fallback))
        }
        #else
        framed(content.background(fallback))
        #endif
    }

    private func framed<V: View>(_ view: V) -> some View {
        view.clipShape(shape).overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }
}
