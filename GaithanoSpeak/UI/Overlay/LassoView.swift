import SwiftUI

/// The circle the user draws while holding the keys: a bright stroke with a soft glow
/// while drawing, settling into a faint fill once it closes, fading once the answer
/// (or a handoff) takes its place.
struct LassoView: View {
    /// In this view's own coordinates (top-left origin).
    var points: [CGPoint]
    var phase: RecordingCoordinator.LassoPhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let closed = phase != .drawing
        let path = Self.smoothPath(points, closed: closed)
        ZStack {
            path.fill(.white.opacity(closed ? 0.12 : 0))
            // A dark halo under the white line keeps it visible on a white page.
            path.stroke(.black.opacity(0.45), style: .init(lineWidth: 5.5, lineCap: .round, lineJoin: .round))
            path.stroke(.white, style: .init(lineWidth: closed ? 2 : 3, lineCap: .round, lineJoin: .round))
                .shadow(color: .white.opacity(reduceMotion ? 0.3 : 0.55), radius: closed ? 4 : 8)
        }
        .opacity(phase == .fading ? 0 : 1)
        .animation(.easeOut(duration: phase == .fading ? 0.5 : 0.35), value: phase)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A stroke through the midpoints of successive samples, with the samples as
    /// control points — smooth without the overshoot a Catmull-Rom spline gives on a
    /// fast, jittery hand.
    static func smoothPath(_ points: [CGPoint], closed: Bool) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { path.addLine(to: $0) }
            return path
        }
        for i in 1..<points.count - 1 {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
        if closed { path.closeSubpath() }
        return path
    }
}
