import SwiftUI

/// The one set of values every surface draws from.
///
/// The overlays are always dark: they float over arbitrary apps, light and dark, and a
/// near-black HUD is the one treatment that reads on both. Windows (Settings,
/// onboarding) use the system's semantic colors instead, so they follow the user's
/// appearance setting.
enum GS {

    // MARK: Color — the HUD ramp

    enum Palette {
        /// The surface. Near-black over a dark material, so it stays legible over a
        /// white page without becoming a hole in a dark one.
        static let hud = Color(red: 12 / 255, green: 12 / 255, blue: 14 / 255).opacity(0.86)
        static let raise = Color.white.opacity(0.06)
        static let raise2 = Color.white.opacity(0.10)
        static let hairline = Color.white.opacity(0.09)

        static let text1 = Color(red: 0.957, green: 0.957, blue: 0.961)
        static let text2 = text1.opacity(0.62)
        static let text3 = text1.opacity(0.40)

        /// The microphone is live. Nothing else is red unless it failed.
        static let recording = Color(red: 1.0, green: 0.30, blue: 0.24)
        /// "Needs you." The only warm color in the chrome, used for nothing else.
        static let attention = Color(red: 1.0, green: 0.70, blue: 0.25)
        static let success = Color(red: 0.37, green: 0.88, blue: 0.54)
        static let failure = Color(red: 1.0, green: 0.42, blue: 0.37)
    }

    // MARK: Space, radius, type

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Radius {
        /// One radius for the capsule and every card it becomes: a 40pt pill is a
        /// 20pt-radius rectangle, so growing into a card never changes its corners.
        static let surface: CGFloat = 20
        static let inner: CGFloat = 12
        static let control: CGFloat = 9
    }

    enum Typeface {
        static let body = Font.system(size: 13)
        static let bodyMedium = Font.system(size: 13, weight: .medium)
        static let title = Font.system(size: 13.5, weight: .semibold)
        static let answer = Font.system(size: 14.5)
        static let caption = Font.system(size: 12)
        static let meta = Font.system(size: 11, design: .monospaced)
        static let key = Font.system(size: 11, weight: .medium)
    }

    // MARK: Motion

    /// Springs for size and position, which have to stay interruptible: an answer
    /// grows a line at a time while it streams, and every delta retargets the spring
    /// from wherever it is. Growing gets a little bounce; shrinking gets none, and is
    /// quicker — the content is already gone and an empty box should not linger.
    enum Motion {
        static let grow = Animation.spring(duration: 0.5, bounce: 0.14)
        static let shrink = Animation.spring(duration: 0.3, bounce: 0)
        static let fade = Animation.easeOut(duration: 0.2)
        /// Reduce Motion keeps the change legible and drops the travel.
        static let reduced = Animation.easeOut(duration: 0.14)

        static func size(growing: Bool, reduce: Bool) -> Animation {
            reduce ? reduced : (growing ? grow : shrink)
        }
    }
}

// MARK: - The HUD surface

/// Near-black over a dark material, with a hairline. Applied to every overlay surface.
struct HUDBackground: View {
    var radius: CGFloat = GS.Radius.surface

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(.ultraThinMaterial)
            .environment(\.colorScheme, .dark)
            .overlay(shape.fill(GS.Palette.hud))
            .overlay(shape.strokeBorder(GS.Palette.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
    }
}

// MARK: - Keycaps

/// A key the user can press, drawn as a key.
struct Keycap: View {
    var key: String
    var body: some View {
        Text(key)
            .font(GS.Typeface.key)
            .foregroundStyle(GS.Palette.text2)
            .padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(GS.Palette.raise2))
    }
}

/// "⌘↩ Insert": a key and what it does, for keyboard-driven overlays that take no clicks.
struct KeyHint: View {
    var key: String
    var action: String
    var body: some View {
        HStack(spacing: 6) {
            Keycap(key: key)
            Text(action).font(GS.Typeface.caption).foregroundStyle(GS.Palette.text2)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Transitions

/// Content swapping inside one surface: the old fades out quickly, the new rises a few
/// points and sharpens in, a beat later, so the two never read as overlapping objects.
struct BlurFade: ViewModifier {
    var active: Bool
    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .blur(radius: active ? 6 : 0)
            .offset(y: active ? 6 : 0)
    }
}

extension AnyTransition {
    static func surfaceContent(reduce: Bool) -> AnyTransition {
        if reduce { return .opacity.animation(GS.Motion.reduced) }
        return .asymmetric(
            insertion: .modifier(active: BlurFade(active: true), identity: BlurFade(active: false))
                .animation(.easeOut(duration: 0.26).delay(0.08)),
            removal: .opacity.animation(.easeOut(duration: 0.12)))
    }
}

// MARK: - Press feedback

/// Buttons scale to 0.96 while pressed — feedback that the click landed.
struct PressableStyle: ButtonStyle {
    var prominent = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(GS.Typeface.bodyMedium)
            .foregroundStyle(prominent ? Color(white: 0.04) : GS.Palette.text1)
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(RoundedRectangle(cornerRadius: GS.Radius.control, style: .continuous)
                .fill(prominent ? GS.Palette.text1 : GS.Palette.raise2))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

// MARK: - Capped scrolling

/// Content that scrolls once it passes `maxHeight`, and is its own height until then —
/// so a short answer gets a short card and a long one doesn't run off the screen.
struct CappedScroll<Content: View>: View {
    var maxHeight: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if DEBUG
        // Offscreen rendering draws scroll views empty; the harness wants the content.
        if UIRenderHarness.isRendering { content().fixedSize(horizontal: false, vertical: true) } else { scroll }
        #else
        scroll
        #endif
    }

    private var scroll: some View {
        ScrollView { content() }
            .scrollIndicators(.automatic)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
    }
}
