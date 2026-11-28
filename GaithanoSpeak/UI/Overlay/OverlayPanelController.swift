import AppKit
import SwiftUI
import SpeakCore

/// Two non-activating floating panels that sit over every app, including full-screen
/// spaces, without stealing key focus: the centre overlay (capsule, answer, handoff,
/// lasso) and the agent dock in the bottom-right corner.
///
/// Both host a SwiftUI tree built once, which observes the coordinator and the fleet
/// itself. This controller only decides where the windows are and whether they're up —
/// it never rebuilds their content, which is what lets every change animate from where
/// it was.
@MainActor
final class OverlayPanelController {
    private let panel: NSPanel
    private let layout = OverlayLayout()
    private var hideTask: Task<Void, Never>?

    /// The agents' cursors: one click-through panel per display that has one, keyed
    /// by the macOS server's display number (1 = main, `NSScreen.screens` order).
    private var cursorPanels: [Int: NSPanel] = [:]
    private let fleet: AgentFleet

    private let dockPanel: NSPanel
    let dock = DockState()
    private var dockScreen: NSRect = .zero

    /// Called when the dock opens or closes, so the hotkey layer can take Y / N / A
    /// only while the user is looking at it.
    var onDockExpandedChange: ((Bool) -> Void)?

    init(coordinator: RecordingCoordinator, fleet: AgentFleet) {
        panel = Self.makePanel()
        // Full-screen and click-through: the centre overlay takes no clicks at all —
        // its controls are keys (esc, ⌘C, ⌘↩), so it can cover the screen and still
        // never swallow one.
        panel.ignoresMouseEvents = true
        let hosting = NSHostingView(rootView: OverlayRootView(coordinator: coordinator, layout: layout))
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.fleet = fleet

        dockPanel = Self.makePanel()
        dockPanel.ignoresMouseEvents = true
        dockPanel.becomesKeyOnlyIfNeeded = true
        let dockHosting = FirstClickHostingView(rootView: AgentDockView(
            fleet: fleet, dock: dock,
            onCopy: { SmartInserter.copyToClipboard($0) },
            onInsert: { text in Task { try? await SmartInserter().insert(text) } }))
        dockHosting.autoresizingMask = [.width, .height]
        dockPanel.contentView = dockHosting
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        return panel
    }

    // MARK: Centre overlay

    /// Keep the overlay on the screen the user is working on, and up while it has
    /// something to show. The content animates itself out; the window is ordered out
    /// a moment later, once that has finished.
    func update(visible: Bool) {
        let frame = activeScreenFrame()
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            layout.screenFrame = frame
            layout.primaryHeight = NSScreen.screens.first?.frame.height ?? frame.height
        }
        if visible {
            hideTask?.cancel(); hideTask = nil
            if !panel.isVisible { panel.orderFrontRegardless() }
        } else if panel.isVisible, hideTask == nil {
            hideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard let self, !Task.isCancelled else { return }
                self.panel.orderOut(nil)
                self.hideTask = nil
            }
        }
    }

    /// Full-screen frame of the screen currently under the mouse.
    private func activeScreenFrame() -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        return screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    // MARK: Agent cursors

    /// A panel over each display that has a cursor on it, and none over the rest.
    func updateCursors() {
        let wanted = Set(fleet.cursors.values.map(\.display))
        for (display, panel) in cursorPanels where !wanted.contains(display) && panel.isVisible {
            panel.orderOut(nil)
        }
        for display in wanted {
            guard NSScreen.screens.indices.contains(display - 1) else { continue }
            let frame = NSScreen.screens[display - 1].frame
            let panel = cursorPanels[display] ?? {
                let panel = Self.makePanel()
                panel.ignoresMouseEvents = true
                let hosting = NSHostingView(rootView: AgentCursorLayer(fleet: fleet, display: display))
                hosting.autoresizingMask = [.width, .height]
                panel.contentView = hosting
                cursorPanels[display] = panel
                return panel
            }()
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    // MARK: Agent dock

    /// Show the dock while any run exists, and open it while the pointer is over it.
    func updateDock(hasRuns: Bool) {
        guard hasRuns else {
            if dock.expanded { setExpanded(false) }
            if dockPanel.isVisible { dockPanel.orderOut(nil) }
            return
        }
        // Pinned to the screen it opened on, so it doesn't jump displays every time
        // the pointer crosses one — the user has to be able to reach it.
        if !dockPanel.isVisible || dockScreen == .zero {
            let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            dockScreen = screen
            let size = NSSize(width: 440, height: min(720, screen.height - 40))
            dockPanel.setFrame(NSRect(x: screen.maxX - size.width, y: screen.minY, width: size.width, height: size.height),
                               display: true)
            dockPanel.orderFrontRegardless()
        }
        let mouse = NSEvent.mouseLocation
        let window = dockPanel.frame
        let r = dock.contentRect
        // The surface in screen coordinates (SwiftUI reports top-left; AppKit is bottom-left).
        let surface = NSRect(x: window.minX + r.minX, y: window.maxY - r.maxY, width: r.width, height: r.height)
        let inside = surface.insetBy(dx: -10, dy: -10).contains(mouse)
        if inside != dock.expanded { setExpanded(inside) }
    }

    private func setExpanded(_ expanded: Bool) {
        dock.expanded = expanded
        // Clicks reach the dock only while it is open under the pointer; collapsed, the
        // corner belongs to whatever app is beneath it.
        dockPanel.ignoresMouseEvents = !expanded
        if !expanded { dock.selectedID = nil }
        onDockExpandedChange?(expanded)
    }
}

/// Hosting view that answers the first click.
///
/// AppKit normally spends the click that brings a window forward, so an approval
/// button would need two presses — the first to focus the panel, the second to
/// actually allow or deny. On a prompt that is holding a purchase, "press it twice"
/// is not a thing anyone should have to discover.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
