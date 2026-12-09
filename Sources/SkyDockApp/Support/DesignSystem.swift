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
        /// Thumbnails, swatches and small chips.
        static let small: CGFloat = 6
        /// Buttons, fields and tab highlights.
        static let control: CGFloat = 8
        /// Grouped rows in Settings (as in System Settings).
        static let group: CGFloat = 10
        /// Cards inside the island.
        static let card: CGFloat = 14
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
