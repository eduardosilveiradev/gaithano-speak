import CoreGraphics

/// Turns a drawn stroke into the region it asks about.
public enum Lasso {
    /// Below this, in points, the drag was a slipped click rather than a circle.
    public static let minimumSide: CGFloat = 12
    /// Breathing room around the stroke. People circle tight, and a crop that clips the
    /// edge of a word leaves the model guessing at the half it can't see.
    public static let padding: CGFloat = 16

    /// The padded bounding box of the stroke, or nil when it's too small to mean
    /// anything. Coordinates are whatever space the points are in.
    public static func region(for points: [CGPoint]) -> CGRect? {
        guard points.count >= 2,
              let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max(),
              max(maxX - minX, maxY - minY) >= minimumSide else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .insetBy(dx: -padding, dy: -padding)
    }
}
