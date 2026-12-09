import AppKit

/// The SkyDock glyph: an island holding an artwork tile and three level bars.
///
/// Geometry matches `Brand/glyph.svg` (a 22-point grid). It's drawn as a vector template image,
/// so it stays sharp at every scale and takes the menu bar's own tint (light, dark, selected).
enum BrandGlyph {
    /// Points across the glyph's grid. The menu bar image is 22 × 14 pt.
    static let gridWidth: CGFloat = 22
    static let gridHeight: CGFloat = 14

    static func templateImage(accessibilityDescription: String = "SkyDock") -> NSImage {
        let image = NSImage(size: NSSize(width: gridWidth, height: gridHeight), flipped: true) { rect in
            NSColor.black.setFill()
            BrandGlyph.path(in: rect).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }

    /// The glyph as one even-odd path scaled into `rect` (flipped coordinates).
    static func path(in rect: NSRect) -> NSBezierPath {
        let scale = min(rect.width / gridWidth, rect.height / gridHeight)
        let originX = rect.midX - gridWidth * scale / 2
        let originY = rect.midY - gridHeight * scale / 2
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
            NSRect(x: originX + x * scale, y: originY + y * scale, width: w * scale, height: h * scale)
        }
        let path = NSBezierPath()
        path.windingRule = .evenOdd
        // Island capsule.
        path.appendRoundedRect(box(1, 2, 20, 10), xRadius: 5 * scale, yRadius: 5 * scale)
        // Artwork tile (cut out).
        path.appendRoundedRect(box(3.5, 4.5, 5, 5), xRadius: 1.6 * scale, yRadius: 1.6 * scale)
        // Level bars (cut out), centred on the island's midline.
        for (x, height) in [(12.6, 3.2), (14.6, 5.6), (16.6, 4.2)] as [(CGFloat, CGFloat)] {
            path.appendRoundedRect(box(x, 7 - height / 2, 1.4, height), xRadius: 0.7 * scale, yRadius: 0.7 * scale)
        }
        return path
    }
}
