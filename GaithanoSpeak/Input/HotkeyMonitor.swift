import Foundation
import CoreGraphics
import Carbon.HIToolbox
import SpeakCore

/// Events the hotkey layer emits (a subset of `DictationEvent`).
enum HotkeyEvent: Sendable {
    /// The chord went down — see `HotkeyChord`.
    case chordDown(HotkeyChord)
    case chordUp(HotkeyChord)
    case otherKeyWhileOptionHeld
    case escPressed
    /// ⌘C while an answer is on screen.
    case copyAnswer
    /// ⌘⏎ while an answer is on screen: insert it at the cursor.
    case insertAnswer
    /// A lasso stroke, in global CoreGraphics coordinates (top-left origin).
    case lassoBegan(CGPoint)
    case lassoMoved(CGPoint)
    case lassoEnded(CGPoint)
    /// Shift went down while the dictation chord is held: send this one to an agent.
    case agentKeyPressed
    /// One of the user's own shortcuts.
    case shortcut(ShortcutAction)
    /// Keys and clicks while the rewrite menu is open.
    case rewriteMenu(RewriteSession.Event)
}

/// The keyboard half of the Agent Mode approval gate.
///
/// Deliberately its own enum rather than three more `HotkeyEvent` cases. Adding a
/// case to `HotkeyEvent` breaks the exhaustive switch in `RecordingCoordinator`,
/// which is owned elsewhere while Agent Mode is being built in parallel — and a
/// separate channel is the version of this that merges cleanly. Fold it into
/// `HotkeyEvent` once the coordinator handles it; the case names are already the
/// ones it will want.
enum HotkeyApprovalEvent: Sendable {
    /// `Y` — run the held call once.
    case approvalAllow
    /// `N` — refuse this one call and let the model reconsider.
    case approvalDeny
    /// `A` — approve every remaining action for the rest of this request.
    case approvalAllowAll

    /// The decision to hand the gate. Named the same as the panel's buttons emit, so
    /// the keyboard and the mouse cannot drift apart.
    var decision: ApprovalDecision {
        switch self {
        case .approvalAllow: return .allow
        case .approvalDeny: return .deny
        case .approvalAllowAll: return .allowAll
        }
    }
}

/// Watches for the push-to-talk chord system-wide using an active `CGEventTap`
/// on a dedicated run-loop thread. Never consumes a modifier (so ⌃⌥-combos keep
/// working); consumes Esc only while a dictation is active, and the bare letters
/// `Y` / `N` / `A` only while an Agent Mode approval is actually pending.
final class HotkeyMonitor: @unchecked Sendable {
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var thread: Thread?
    private var shouldStop = false
    /// Whether the event tap is currently live (Accessibility granted + installed).
    private(set) var isTapActive = false

    // Configuration + live state, guarded by `lock`.
    private let lock = NSLock()
    /// The chord currently held, or nil. Also the `wasHeld` flag the keyDown path
    /// reads to spot a modifier combo.
    private var activeChord: HotkeyChord?
    private var active = false   // recording or processing — controls Esc consumption
    private var panelPresented = false  // an answer is on screen — enables ⌘C / ⌘⏎ / Esc
    private var approvalPending = false // the agent is stopped at the gate — enables Y / N / A
    private var lassoArmed = false      // a recording is live — enables drawing with the mouse
    private var lassoHandsFree = false  // that recording is hands-free: ⌥ must be held to draw
    private var drawing = false         // a stroke is in progress
    private var shortcuts: [(shortcut: KeyShortcut, action: ShortcutAction)] = []
    private var rewriteMenuOpen = false // enables ↑ ↓ ↩ and 1–9
    private var rewriteBusy = false     // a rewrite is on screen in any form — enables Esc

    /// Called on the main actor for each hotkey event.
    var onEvent: (@Sendable (HotkeyEvent) -> Void)?

    /// Called on the main actor when the user answers an approval from the keyboard.
    /// Only ever fires while `setApprovalPending(true)` is in force.
    var onApprovalEvent: (@Sendable (HotkeyApprovalEvent) -> Void)?

    private static let kEsc: Int64 = 53
    private static let kC: Int64 = 8
    private static let kReturn: Int64 = 36
    private static let kA: Int64 = 0
    private static let kY: Int64 = 16
    private static let kN: Int64 = 45
    private static let kUp: Int64 = 126
    private static let kDown: Int64 = 125
    private static let kKeypadEnter: Int64 = 76
    /// 1–9 along the top row, by position, so they work on layouts that need Shift there.
    private static let digits: [Int64] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    /// Every modifier that makes a keypress something other than a bare letter.
    /// `.maskNonCoalesced` and friends are always set on a real event, so testing
    /// `flags.isEmpty` would never be true and the approval keys would never fire.
    private static let modifierMask: CGEventFlags = [
        .maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn
    ]

    /// Whether a dictation is active (set by the coordinator) — gates Esc consumption.
    func setActive(_ active: Bool) {
        lock.lock(); self.active = active; lock.unlock()
    }

    /// Whether a Talk answer is on screen. While it is, we consume ⌘C and ⌘⏎ so they
    /// act on the answer rather than on whatever app is frontmost.
    func setAnswerPanelPresented(_ presented: Bool) {
        lock.lock(); self.panelPresented = presented; lock.unlock()
    }

    /// Whether Agent Mode is holding a tool call at the approval gate.
    ///
    /// This flag is the entire licence to consume `Y`, `N` and `A`. They are ordinary
    /// letters, so a wider window would swallow a keystroke out of every text field on
    /// the machine — the same reason ⌘C is only taken while an answer panel is up. It
    /// must be cleared the moment the gate resolves, including when the run is
    /// cancelled or fails out from under it.
    func setApprovalPending(_ pending: Bool) {
        lock.lock(); self.approvalPending = pending; lock.unlock()
    }

    /// Whether the mouse may draw a lasso. This is a licence to swallow clicks, so it is
    /// granted only while a recording is live, and a press is only taken while the chord
    /// is physically held — or, hands-free, while Option is. Outside that the mouse
    /// belongs to the user; a stroke already in progress is allowed to finish.
    func setLassoArmed(_ armed: Bool, handsFree: Bool) {
        lock.lock(); lassoArmed = armed; lassoHandsFree = handsFree; lock.unlock()
    }

    /// The user's shortcuts. Pass none to let every key through, as while one is being
    /// recorded in Settings.
    func setShortcuts(_ new: [(shortcut: KeyShortcut, action: ShortcutAction)]) {
        lock.lock(); shortcuts = new; lock.unlock()
    }

    /// Whether the rewrite menu is open, which takes the arrows, Return and the number
    /// keys, and whether a rewrite is on screen at all, which takes Esc.
    func setRewrite(menuOpen: Bool, busy: Bool) {
        lock.lock(); rewriteMenuOpen = menuOpen; rewriteBusy = busy; lock.unlock()
    }

    func start() {
        guard thread == nil else { return }
        let thread = Thread { [weak self] in self?.runLoop() }
        thread.name = "com.gaithano.speak.hotkey"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    private func runLoop() {
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        // Retry until the tap can be created. tapCreate returns nil until
        // Accessibility is granted, so this self-heals when the user grants it
        // mid-session — no relaunch needed.
        var port: CFMachPort?
        while !shouldStop {
            port = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: hotkeyTapCallback,
                userInfo: refcon
            )
            if port != nil { break }
            Log.hotkey.notice("Event tap unavailable (Accessibility not yet granted); retrying…")
            Thread.sleep(forTimeInterval: 1.0)
        }
        guard let port, !shouldStop else { return }

        self.tapPort = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        isTapActive = true
        Log.hotkey.info("Hotkey tap installed")
        CFRunLoopRun()
    }

    func stop() {
        shouldStop = true
        isTapActive = false
        if let port = tapPort {
            CGEvent.tapEnable(tap: port, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        tapPort = nil
        runLoopSource = nil
    }

    // Called from the C callback (on the tap thread).
    func handle(type: CGEventType, event: CGEvent) -> Bool {
        // Re-enable if the system disabled our tap (timeout / user input).
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = tapPort { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }

        if type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp {
            return handleMouse(type: type, event: event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        lock.lock()
        let wasHeld = self.activeChord != nil
        let isActive = self.active
        let hasPanel = self.panelPresented
        let hasApproval = self.approvalPending
        let shortcuts = self.shortcuts
        let menuOpen = self.rewriteMenuOpen
        let hasRewrite = self.rewriteBusy
        lock.unlock()

        if type == .flagsChanged {
            // Recompute the whole picture from this event rather than tracking
            // per-key transitions: `flagsChanged` carries the full modifier state, so
            // a missed event (the tap being re-enabled after a timeout, a key released
            // while another app had a higher-priority tap) heals on the next one
            // instead of leaving a chord stuck down.
            let held = Self.heldModifiers(in: event.flags)
            lock.lock()
            let previous = activeChord
            let resolved = ChordResolver.resolve(held: held, active: previous)
            activeChord = resolved
            lock.unlock()
            if resolved != previous {
                if let previous { emit(.chordUp(previous)) }
                if let resolved { emit(.chordDown(resolved)) }
            }
            if resolved != nil && event.flags.contains(.maskShift) {
                emit(.agentKeyPressed)
            }
            return false // never consume the modifier
        }

        if type == .keyDown {
            // Only a keyboard gives commands; posted events carry their sender's pid.
            // Our own typing uses key code 0, which is `A`, so dictating a short text
            // beside a waiting approval would answer "allow all". An agent's Esc or Y
            // would likewise cancel the user's recording or approve its own request.
            if event.getIntegerValueField(.eventSourceUnixProcessID) != 0 { return false }
            let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if let hit = shortcuts.first(where: { Self.matches($0.shortcut, keyCode: keyCode, flags: event.flags) }) {
                if !repeated { emit(.shortcut(hit.action)) }
                return true
            }
            if keyCode == Self.kEsc {
                if isActive || hasPanel || hasApproval || hasRewrite {
                    emit(.escPressed)
                    return true // consume Esc while active or showing an answer
                }
                return false
            }
            // The rewrite menu's keys, bare only. Anything else means the user went back
            // to their document: the menu closes and the key goes where it was meant.
            if menuOpen && !wasHeld {
                if event.flags.isDisjoint(with: Self.modifierMask.subtracting(.maskSecondaryFn)),
                   let choice = Self.menuEvent(for: keyCode) {
                    if !repeated || keyCode == Self.kUp || keyCode == Self.kDown { emit(.rewriteMenu(choice)) }
                    return true
                }
                emit(.rewriteMenu(.interrupted))
                return false
            }
            // Answer-panel shortcuts. Consumed so they don't also reach the app
            // underneath — ⌘C especially would otherwise clobber the user's clipboard
            // with whatever that app had selected.
            if hasPanel {
                let flags = event.flags
                if keyCode == Self.kC && flags.contains(.maskCommand) {
                    emit(.copyAnswer)
                    return true
                }
                // ⌘⏎ rather than ⌥⏎: Option is half the dictation chord, so holding it would
                // start a new recording before Return ever arrived.
                if keyCode == Self.kReturn && flags.contains(.maskCommand) {
                    emit(.insertAnswer)
                    return true
                }
            }
            // Agent Mode approval keys, bare only. A modified press (⌘A, ⌃N) belongs
            // to whatever app is frontmost and passes straight through; only the
            // unmodified letter is ours, and only inside the gate's window.
            if hasApproval && event.flags.intersection(Self.modifierMask).isEmpty {
                let decision: HotkeyApprovalEvent? = switch keyCode {
                case Self.kY: .approvalAllow
                case Self.kN: .approvalDeny
                case Self.kA: .approvalAllowAll
                default: nil
                }
                if let decision {
                    // Autorepeat is consumed but not emitted: holding `A` down would
                    // otherwise resolve this approval and then race the next one the
                    // runtime raises, answering a question the user never read.
                    if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                        emitApproval(decision)
                    }
                    return true
                }
            }
            // Any other key while one of our chords is physically held → combo.
            if wasHeld {
                emit(.otherKeyWhileOptionHeld)
            }
            return false
        }

        return false
    }

    /// Mouse events, while a lasso may be drawn. Consumed for the whole stroke: a
    /// Control-held click would otherwise reach the app as a right-click, and the drag
    /// would select text under the circle the user is drawing.
    private func handleMouse(type: CGEventType, event: CGEvent) -> Bool {
        lock.lock()
        let armed = lassoArmed
        let handsFree = lassoHandsFree
        let chordHeld = activeChord != nil
        let inStroke = drawing
        let menuOpen = rewriteMenuOpen
        lock.unlock()

        let point = event.location
        switch type {
        case .leftMouseDown:
            // The menu takes no clicks itself, so a click is always for the app beneath.
            if menuOpen { emit(.rewriteMenu(.interrupted)) }
            let optionHeld = event.flags.contains(.maskAlternate)
            guard armed, chordHeld || (handsFree && optionHeld) else { return false }
            lock.lock(); drawing = true; lock.unlock()
            emit(.lassoBegan(point))
            return true
        case .leftMouseDragged:
            guard inStroke else { return false }
            emit(.lassoMoved(point))
            return true
        default:
            guard inStroke else { return false }
            lock.lock(); drawing = false; lock.unlock()
            emit(.lassoEnded(point))
            return true
        }
    }

    /// Exact modifiers: ⌃⇧⌘R is not ⌃⌘R. Fn and Caps Lock don't count.
    private static func matches(_ shortcut: KeyShortcut, keyCode: Int64, flags: CGEventFlags) -> Bool {
        guard Int64(shortcut.keyCode) == keyCode else { return false }
        var held: KeyShortcut.Modifiers = []
        if flags.contains(.maskControl) { held.insert(.control) }
        if flags.contains(.maskAlternate) { held.insert(.option) }
        if flags.contains(.maskShift) { held.insert(.shift) }
        if flags.contains(.maskCommand) { held.insert(.command) }
        return held == shortcut.modifiers
    }

    private static func menuEvent(for keyCode: Int64) -> RewriteSession.Event? {
        switch keyCode {
        case kUp: .moved(-1)
        case kDown: .moved(1)
        case kReturn, kKeypadEnter: .confirmed
        default: digits.firstIndex(of: keyCode).map { .picked($0) }
        }
    }

    /// Read left/right Control and Option out of an event's flags.
    ///
    /// `.maskControl` / `.maskAlternate` are set by *either* side and so cannot tell
    /// ⌃⌥ on the left (dictation) from ⌃⌥ on the right (left free for every other
    /// app's shortcuts). The device-dependent bits below
    /// (`NX_DEVICEL*` / `NX_DEVICER*`, from `IOKit/hidsystem/IOLLEvent.h`) are the
    /// only place that side survives in a `CGEvent`.
    private static func heldModifiers(in flags: CGEventFlags) -> HeldModifiers {
        let raw = flags.rawValue
        var held: HeldModifiers = []
        if raw & 0x0000_0001 != 0 { held.insert(.leftControl) }
        if raw & 0x0000_2000 != 0 { held.insert(.rightControl) }
        if raw & 0x0000_0020 != 0 { held.insert(.leftOption) }
        if raw & 0x0000_0040 != 0 { held.insert(.rightOption) }
        return held
    }

    private func emit(_ event: HotkeyEvent) {
        let handler = onEvent
        DispatchQueue.main.async { handler?(event) }
    }

    private func emitApproval(_ event: HotkeyApprovalEvent) {
        let handler = onApprovalEvent
        DispatchQueue.main.async { handler?(event) }
    }
}

/// Top-level C callback. Reads back the monitor from `userInfo` and forwards.
private func hotkeyTapCallback(proxy: CGEventTapProxy,
                               type: CGEventType,
                               event: CGEvent,
                               userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
    let consume = monitor.handle(type: type, event: event)
    return consume ? nil : Unmanaged.passUnretained(event)
}
