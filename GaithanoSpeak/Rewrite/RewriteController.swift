import AppKit
import Observation
import SpeakCore

/// Runs `RewriteSession` against the real selection, model and clipboard, the way
/// `RecordingCoordinator` runs the dictation reducer.
@MainActor
@Observable
final class RewriteController {
    private(set) var session = RewriteSession()

    @ObservationIgnored private let model = RewriteModel()
    @ObservationIgnored private let inserter = SmartInserter()
    @ObservationIgnored private var workTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// The app the text was selected in. A result never goes into a different one.
    @ObservationIgnored private var sourcePID: pid_t?

    @ObservationIgnored var settings: () -> AppSettings = { .default }
    @ObservationIgnored var vocabulary: () -> [String] = { [] }
    /// After every change, so the hotkey layer can be given or refused keys.
    @ObservationIgnored var onChange: () -> Void = {}

    var state: RewriteSession.State { session.state }

    /// Whether there is anything on screen.
    var isVisible: Bool {
        switch session.state {
        // Reading usually takes a few milliseconds. Drawing it would only flicker.
        case .idle, .reading: false
        default: true
        }
    }

    /// Whether Esc has something to do here. A notice goes away by itself, so it leaves
    /// Esc to the app underneath.
    var takesEsc: Bool {
        if case .notice = session.state { return false }
        return isVisible
    }

    func send(_ event: RewriteSession.Event) {
        switch event {
        case .requested, .requestedStyle, .requestedWithText:
            let settings = settings()
            session.styles = settings.rewriteStyles
            session.maxCharacters = RewriteModel.maxCharacters(settings)
        default: break
        }
        let before = session.state
        let effects = session.handle(event)
        if begins(event, before: before) {
            noticeTask?.cancel()
            sourcePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            AccessibilityContext.prepareFrontmostApp()
            model.prewarm(settings())
        }
        for effect in effects { run(effect) }
        onChange()
    }

    /// Whether this event started a rewrite, rather than being ignored or closing one:
    /// the app in front right now is the one the text belongs to.
    private func begins(_ event: RewriteSession.Event, before: RewriteSession.State) -> Bool {
        switch event {
        case .requested, .requestedStyle:
            return session.state == .reading && before != .reading
        case let .requestedWithText(text):
            if case .choosing = session.state { return session.selection == text }
            return false
        default:
            return false
        }
    }

    private func run(_ effect: RewriteSession.Effect) {
        switch effect {
        case .readSelection:
            workTask?.cancel()
            workTask = Task { [weak self] in
                let text = await SelectionReader.read()
                guard !Task.isCancelled else { return }
                self?.send(.selectionRead(text))
            }
        case let .rewrite(passage, instruction):
            let settings = settings(), vocabulary = vocabulary(), model = model
            workTask?.cancel()
            workTask = Task { [weak self] in
                do {
                    let text = try await model.rewrite(passage, instruction: instruction,
                                                       vocabulary: vocabulary, settings: settings)
                    guard !Task.isCancelled else { return }
                    self?.send(.rewritten(text))
                } catch {
                    guard !Task.isCancelled else { return }
                    Log.format.error("Rewrite failed: \(error.localizedDescription, privacy: .public)")
                    self?.send(.failed(RewriteModel.describe(error, settings: settings)))
                }
            }
        case let .replaceSelection(text):
            let original = session.selection
            workTask = Task { [weak self, inserter, sourcePID] in
                do {
                    try await inserter.insert(text, onlyIf: {
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == sourcePID
                            && SelectionReader.canReplace(original)
                    })
                    self?.send(.replaced)
                } catch InsertionError.targetChanged {
                    self?.send(.replaceUnsafe)
                } catch {
                    Log.insert.error("Rewrite insert failed: \(error.localizedDescription, privacy: .public)")
                    self?.send(.replaceUnsafe)
                }
            }
        case let .insert(text):
            Task { [inserter] in
                await CommandKey.waitForRelease()
                do { try await inserter.insert(text) } catch { SmartInserter.copyToClipboard(text) }
            }
        case .cancelWork:
            workTask?.cancel(); workTask = nil
        case .scheduleNoticeDismiss:
            noticeTask?.cancel()
            noticeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                self?.send(.noticeExpired)
            }
        }
    }

    #if DEBUG
    func debugPose(_ session: RewriteSession) { self.session = session }
    #endif
}
