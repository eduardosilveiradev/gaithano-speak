import SwiftUI

/// Where an agent is pointing: a display in the macOS server's numbering (1 = main,
/// the order of `NSScreen.screens`) and a point on it, top-left origin.
struct AgentCursor: Equatable {
    var display: Int
    var point: CGPoint
    /// Bumped on every click, so the ring replays even on the same spot.
    var clicks: Int
    var label: String
    var tint: Int
}

/// One arrow per agent that has touched the screen, so the user can see what is
/// acting and where before it lands. Colour plus a name chip, the multiplayer-cursor
/// convention: it must never read as the user's own pointer.
struct AgentCursorLayer: View {
    let fleet: AgentFleet
    /// The display this layer covers; it draws only the cursors on it.
    var display = 1

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(fleet.cursors.keys.sorted(), id: \.self) { id in
                if let cursor = fleet.cursors[id], cursor.display == display {
                    AgentCursorView(cursor: cursor)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .topLeading)))
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: fleet.cursors.keys.sorted())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct AgentCursorView: View {
    let cursor: AgentCursor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// False for the instant of a click (ring small and visible, arrow pressed), then
    /// animated to true (ring grown and faded, arrow released).
    @State private var ring = true

    /// White label text on each measures 5.2–5.6:1.
    static let tints: [Color] = [
        Color(red: 0.15, green: 0.39, blue: 0.92),
        Color(red: 0.50, green: 0.27, blue: 0.86),
        Color(red: 0.03, green: 0.47, blue: 0.42),
    ]

    private var tint: Color { Self.tints[cursor.tint % Self.tints.count] }

    var body: some View {
        // A zero-size anchor at the point, with the cursor hung off its top-left: the
        // arrow's tip is the point, whatever size the label makes the whole thing.
        Color.clear.frame(width: 0, height: 0)
            .overlay(alignment: .topLeading) { cursorBody.fixedSize() }
            .position(cursor.point)
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.12),
                       value: cursor.point)
            .task(id: cursor.clicks) {
                // The click lands when the glide does: the proxy holds the real click
                // back by the same lead, so ring and click arrive together.
                if !reduceMotion { try? await Task.sleep(for: .milliseconds(380)) }
                ring = false
                withAnimation(.easeOut(duration: 0.35)) { ring = true }
            }
    }

    private var cursorBody: some View {
        ZStack(alignment: .topLeading) {
            // The click: a ring from the tip, out and gone in a third of a second.
            Circle()
                .stroke(tint, lineWidth: 2)
                .frame(width: 28, height: 28)
                .scaleEffect(ring && !reduceMotion ? 1.4 : 0.5)
                .opacity(ring ? 0 : 0.9)
                .offset(x: -14, y: -14)

            ArrowShape()
                .fill(tint)
                .overlay(ArrowShape().stroke(.white, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round)))
                .frame(width: 18, height: 24)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .scaleEffect(ring && !reduceMotion ? 1 : (reduceMotion ? 1 : 0.88), anchor: .topLeading)

            Text(cursor.label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(tint))
                .fixedSize()
                .offset(x: 16, y: 22)
        }
    }
}

/// The classic pointer silhouette, tip at the top-left.
private struct ArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: 0, y: h * 0.82))
        p.addLine(to: CGPoint(x: w * 0.27, y: h * 0.62))
        p.addLine(to: CGPoint(x: w * 0.47, y: h))
        p.addLine(to: CGPoint(x: w * 0.64, y: h * 0.93))
        p.addLine(to: CGPoint(x: w * 0.45, y: h * 0.56))
        p.addLine(to: CGPoint(x: w * 0.82, y: h * 0.56))
        p.closeSubpath()
        return p
    }
}
