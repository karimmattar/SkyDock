import SwiftUI

/// The island silhouette: flush with the top screen edge, concave "ears" at the top
/// corners that blend into the bezel (like the hardware notch), and rounded bottom corners.
///
/// Every corner eases in and out of its turn, like Apple's continuous corners, instead of
/// being a plain circular arc: the curve starts earlier along the straight edge and has no
/// visible kink where it meets it. That is what makes the island read as part of the
/// hardware rather than a box pasted under the menu bar.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    /// How far a bottom corner's curve reaches along each edge, as a multiple of its radius.
    /// Apple's continuous corners reach about 1.5 times the radius.
    private static let bottomReach: CGFloat = 1.5
    /// How far down the side an ear's curve reaches, as a multiple of its width.
    private static let earDepth: CGFloat = 1.2
    /// Where the curve's control points sit between each end and the corner (0 is the corner).
    /// With the reach above, 0.19 puts the middle of the curve where a circular arc of the
    /// same radius would be, so the corner looks as round as `bottomRadius` says.
    private static let pull: CGFloat = 0.19

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ear = max(0, min(topRadius, rect.width / 4))
        let earDepth = min(ear * Self.earDepth, rect.height / 2)
        let bodyWidth = rect.width - 2 * ear
        let reach = max(0, min(bottomRadius * Self.bottomReach, bodyWidth / 2, rect.height - earDepth))
        let left = rect.minX + ear
        let right = rect.maxX - ear

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Top-left ear: from the top edge, curving down into the left side.
        path.addSmoothCorner(corner: CGPoint(x: left, y: rect.minY),
                             to: CGPoint(x: left, y: rect.minY + earDepth), pull: Self.pull)
        path.addLine(to: CGPoint(x: left, y: rect.maxY - reach))
        // Bottom-left.
        path.addSmoothCorner(corner: CGPoint(x: left, y: rect.maxY),
                             to: CGPoint(x: left + reach, y: rect.maxY), pull: Self.pull)
        path.addLine(to: CGPoint(x: right - reach, y: rect.maxY))
        // Bottom-right.
        path.addSmoothCorner(corner: CGPoint(x: right, y: rect.maxY),
                             to: CGPoint(x: right, y: rect.maxY - reach), pull: Self.pull)
        path.addLine(to: CGPoint(x: right, y: rect.minY + earDepth))
        // Top-right ear.
        path.addSmoothCorner(corner: CGPoint(x: right, y: rect.minY),
                             to: CGPoint(x: rect.maxX, y: rect.minY), pull: Self.pull)
        path.closeSubpath()
        return path
    }
}

private extension Path {
    /// Turns the corner at `corner` with one cubic curve from the current point to `end`.
    /// Both control points sit on the straight edges, `pull` of the way from the corner
    /// back toward each end, so the curve leaves and joins each edge smoothly.
    mutating func addSmoothCorner(corner: CGPoint, to end: CGPoint, pull: CGFloat) {
        guard let start = currentPoint else { return }
        let control1 = CGPoint(x: corner.x + (start.x - corner.x) * pull, y: corner.y + (start.y - corner.y) * pull)
        let control2 = CGPoint(x: corner.x + (end.x - corner.x) * pull, y: corner.y + (end.y - corner.y) * pull)
        addCurve(to: end, control1: control1, control2: control2)
    }
}
