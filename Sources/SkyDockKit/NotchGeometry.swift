import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Pure geometry for placing the island. All rects are in AppKit screen coordinates
/// (origin bottom-left, y grows upward).
public struct NotchGeometry: Equatable {
    /// Full frame of the screen.
    public let screenFrame: CGRect
    /// The hardware cutout (or the virtual notch on displays without one).
    public let notchRect: CGRect
    public let hasHardwareNotch: Bool

    public init(screenFrame: CGRect, notchRect: CGRect, hasHardwareNotch: Bool) {
        self.screenFrame = screenFrame
        self.notchRect = notchRect
        self.hasHardwareNotch = hasHardwareNotch
    }

    /// Builds geometry from the values `NSScreen` exposes.
    /// - Parameters:
    ///   - safeAreaTop: `screen.safeAreaInsets.top` (0 on displays without a notch).
    ///   - auxiliaryLeftWidth/auxiliaryRightWidth: widths of `auxiliaryTopLeftArea`/`auxiliaryTopRightArea`.
    ///   - menuBarHeight: height to use for the virtual notch on notch-less displays.
    ///   - virtualSize: preferred size of the virtual notch.
    public static func make(screenFrame: CGRect,
                            safeAreaTop: CGFloat,
                            auxiliaryLeftWidth: CGFloat?,
                            auxiliaryRightWidth: CGFloat?,
                            menuBarHeight: CGFloat,
                            virtualSize: CGSize = CGSize(width: 190, height: 32)) -> NotchGeometry {
        if safeAreaTop > 0, let left = auxiliaryLeftWidth, let right = auxiliaryRightWidth {
            let width = screenFrame.width - left - right
            if width > 40, width < screenFrame.width * 0.6 {
                let rect = CGRect(x: screenFrame.minX + left,
                                  y: screenFrame.maxY - safeAreaTop,
                                  width: width,
                                  height: safeAreaTop)
                return NotchGeometry(screenFrame: screenFrame, notchRect: rect, hasHardwareNotch: true)
            }
        }
        let height = max(22, min(virtualSize.height, menuBarHeight > 0 ? max(menuBarHeight, 24) : virtualSize.height))
        let width = min(virtualSize.width, screenFrame.width * 0.5)
        let rect = CGRect(x: screenFrame.midX - width / 2,
                          y: screenFrame.maxY - height,
                          width: width,
                          height: height)
        return NotchGeometry(screenFrame: screenFrame, notchRect: rect, hasHardwareNotch: false)
    }

    /// Frame for a window of `size`, horizontally centered on the notch and touching the top edge.
    /// Keeps the window on-screen.
    public func windowFrame(for size: CGSize) -> CGRect {
        var x = notchRect.midX - size.width / 2
        x = max(min(x, screenFrame.maxX - size.width), screenFrame.minX)
        return CGRect(x: x.rounded(), y: (screenFrame.maxY - size.height).rounded(),
                      width: size.width.rounded(), height: size.height.rounded())
    }

    /// The interactive region for a given visible island size (top-centered on the notch).
    public func islandRect(for size: CGSize) -> CGRect {
        windowFrame(for: size)
    }

    /// Slightly enlarged hover zone so the island is easy to hit with the pointer
    /// (the very top screen edge is included — Fitts' law).
    public func hoverRect(for size: CGSize, padding: CGFloat = 8) -> CGRect {
        let r = islandRect(for: size)
        return CGRect(x: r.minX - padding, y: r.minY - padding, width: r.width + padding * 2, height: r.height + padding + 1)
    }
}

/// Simple point-in-rect test that treats the top edge as inclusive (the cursor sits at
/// y == maxY when pushed against the top of the screen).
public func notchContains(_ rect: CGRect, _ point: CGPoint) -> Bool {
    point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
}
