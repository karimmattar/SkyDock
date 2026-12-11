import AppKit
import SwiftUI
import SkyDockKit

/// SkyDock's design tokens.
///
/// The values follow Apple's Human Interface Guidelines for macOS: the system font's text
/// styles (see `docs/DesignSystem.md`), a 4-point spacing grid, continuous corners that are
/// concentric with their container, Liquid Glass for controls that float above content,
/// system colors for status, and motion and transparency that respect the accessibility
/// settings. Views use these names instead of literal numbers, so the island, Settings and
/// the tour stay consistent.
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

    /// Corner radii. Always used with `style: .continuous`, like Apple's own shapes. Nested
    /// shapes are concentric: a card's radius is the island's radius minus the island's inset,
    /// and a row's radius is the card's radius minus the card's padding.
    enum Radius {
        /// Thumbnails, swatches and small chips.
        static let small: CGFloat = 6
        /// Buttons, fields and tab highlights.
        static let control: CGFloat = 8
        /// Rows and tiles inside a card (card radius minus card padding).
        static let row: CGFloat = 10
        /// Grouped rows in Settings (as in System Settings).
        static let group: CGFloat = 10
        /// Cards inside the island: `Island.bottomRadius - Island.inset`.
        static let card: CGFloat = 18
        /// Panels in the welcome tour and other windows.
        static let panel: CGFloat = 14
        /// Large enough that a continuous rounded rectangle becomes a capsule at any height.
        static let capsule: CGFloat = 1_000
    }

    /// Fixed sizes that keep controls comfortable to hit.
    enum Size {
        /// Smallest clickable area in the island (Apple's minimum for macOS controls is 20–28 pt).
        static let minHitTarget: CGFloat = 24
        /// Tab buttons in the island's header.
        static let tabHeight: CGFloat = 28
        /// Icon tiles in the Settings sidebar, as in System Settings.
        static let sidebarTile: CGFloat = 22
    }

    /// The expanded island's geometry.
    enum Island {
        /// Corner radius at the bottom of the expanded island.
        static let bottomRadius: CGFloat = 32
        /// Space between the island's edge and its cards.
        static let inset: CGFloat = 14
        /// Space between cards.
        static let gutter: CGFloat = 10
        /// Padding inside a card.
        static let cardPadding: CGFloat = 12
    }

    /// Liquid Glass. Controls float above content on glass; content sits on quieter panes.
    /// On macOS 26 (when built with its SDK) controls use the system's Liquid Glass; elsewhere
    /// the same look is drawn with a translucent fill, a top sheen and a specular rim.
    enum Glass {
        /// How dark the island's glass body is over the blurred desktop (0 clear, 1 black).
        static let islandDimming: Double = 0.42
        /// Height of the fade from the notch's solid black into the glass body.
        static let notchFade: CGFloat = 30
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
    static let islandTertiary = island(0.40, increased: 0.68)
    static let islandCard = island(0.07, increased: 0.14)
    static let islandCardHover = island(0.12, increased: 0.22)
    static let islandSeparator = island(0.10, increased: 0.30)
    static let islandFill = island(0.08, increased: 0.16)

    // Status uses Apple's system colors, which adapt to light and dark appearance.
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let failure = Color(nsColor: .systemRed)
    static let claude = Color(.sRGB, red: 0.85, green: 0.47, blue: 0.34, opacity: 1)

    static func style(_ style: NotifyStyle, accent: Color) -> Color {
        switch style {
        case .info: return accent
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

extension AccentChoice {
    /// `.system` follows the accent color chosen in System Settings → Appearance.
    var color: Color {
        self == .system ? Color(nsColor: .controlAccentColor) : Color(rgb: rgb)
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

/// How a glass surface reads against what's behind it.
enum GlassLevel {
    /// A content pane: cards and grouped lists. Quiet, so content stays in front.
    case pane
    /// A control at rest: buttons, fields, chips.
    case control
    /// A control under the pointer.
    case hover
    /// A pressed control, or the selected item of a group (the selected tab).
    case pressed

    fileprivate var fill: Double {
        switch self {
        case .pane: return 0.06
        case .control: return 0.09
        case .hover: return 0.14
        case .pressed: return 0.2
        }
    }

    fileprivate var sheen: Double {
        switch self {
        case .pane: return 0.035
        case .control, .hover, .pressed: return 0.07
        }
    }

    fileprivate var rim: (top: Double, bottom: Double) {
        switch self {
        case .pane: return (0.13, 0.04)
        case .control: return (0.22, 0.06)
        case .hover, .pressed: return (0.3, 0.08)
        }
    }
}

/// Glass behind a control or pane, shaped like `shape`.
///
/// Controls (`level` other than `.pane`) use the system's Liquid Glass on macOS 26 when SkyDock
/// is built with the macOS 26 SDK. Everywhere else, and for panes (Apple reserves Liquid Glass
/// for the layer of controls above content), the look is drawn with plain shapes: a translucent
/// fill brighter at the top (the sheen) and a thin specular rim that catches light along the top
/// edge. That is cheap (two shape fills, no blur), so it can sit behind every row and button.
/// With a tint, the fill takes the tint's color, like tinted Liquid Glass.
struct GlassShape<S: InsettableShape>: View {
    let shape: S
    var level: GlassLevel = .control
    var tint: Color? = nil
    var tintOpacity: Double = 0.26
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), level != .pane, contrast != .increased {
            systemGlass
        } else {
            drawnGlass
        }
        #else
        drawnGlass
        #endif
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private var systemGlass: some View {
        let glass = tint.map { Glass.regular.tint($0.opacity(min(1, tintOpacity + 0.3))) } ?? Glass.regular
        // Hover and press brighten the glass a little, as the drawn version does.
        return shape.fill(Color.white.opacity(level == .pressed ? 0.08 : level == .hover ? 0.05 : 0))
            .glassEffect(glass, in: shape)
    }
    #endif

    private var drawnGlass: some View {
        let increased = contrast == .increased
        let base = tint.map { $0.opacity(tintOpacity + (level == .hover ? 0.08 : level == .pressed ? 0.16 : 0)) }
            ?? Color.white.opacity(level.fill * (increased ? 1.8 : 1))
        return ZStack {
            shape.fill(base)
            shape.fill(LinearGradient(colors: [Color.white.opacity(level.sheen), Color.white.opacity(0)],
                                      startPoint: .top, endPoint: .center))
            shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(level.rim.top * (increased ? 1.6 : 1)),
                                                       Color.white.opacity(level.rim.bottom * (increased ? 2.5 : 1))],
                                              startPoint: .top, endPoint: .bottom),
                               lineWidth: increased ? 1 : 0.75)
        }
    }
}

/// Blur of whatever is behind the island's window (the desktop, other apps), shaped like the
/// island. The blur is done by the window server, so it costs SkyDock nothing per frame.
/// `NSVisualEffectView` shapes its behind-window blur with `maskImage`: a 9-part resizable
/// image of the island's silhouette, so it stays exact at every size.
struct IslandBlurView: NSViewRepresentable {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    final class Coordinator {
        var radii: (CGFloat, CGFloat) = (-1, -1)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        let top = topRadius.rounded(), bottom = bottomRadius.rounded()
        guard context.coordinator.radii != (top, bottom) else { return }
        context.coordinator.radii = (top, bottom)
        view.maskImage = Self.mask(top: top, bottom: bottom)
    }

    static func mask(top: CGFloat, bottom: CGFloat) -> NSImage {
        let side = top + bottom
        let size = NSSize(width: side * 2 + 1, height: top + bottom + 1)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(NotchShape(topRadius: top, bottomRadius: bottom).path(in: rect).cgPath)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        image.capInsets = NSEdgeInsets(top: top, left: side, bottom: bottom, right: side)
        image.resizingMode = .stretch
        return image
    }
}
