# Gaithano Speak — Manual Verification Checklist

Automated tests cover the pure logic (`swift test` in `Packages/SpeakCore`, 423 tests).
Everything below needs a human because it touches TCC, the event tap, the
pasteboard, and cross-app focus — none of which CI can honestly exercise.

## Setup
- [ ] Build a signed app: `Scripts/build-app.sh debug`
- [ ] Launch `build/Gaithano Speak.app`; grant Microphone + Accessibility when asked (Screen Recording is optional, for circling)
- [ ] Complete onboarding; confirm the Parakeet model downloads and reports ready
- [ ] Menu bar icon appears; no Dock icon

## Core loop — run each in TextEdit, Notes, Safari (text field), Slack, Terminal, Xcode
- [ ] Hold left ⌃⌥, say a sentence, release → polished text lands at the cursor
- [ ] Right ⌃⌥ does nothing
- [ ] Latency from key-release to inserted text feels ≲ 1.5 s (check `os_signpost` intervals in Instruments: `capture`, `asr`, `format`, `insert`)
- [ ] Filler words removed, punctuation + capitalization added (formatting on)
- [ ] Toggle formatting off → raw-but-cleaned text still inserts

## Gestures
- [ ] Double-tap left ⌃⌥ → locks hands-free; the capsule shows "Hands-free"; press it again to stop
- [ ] Hands-free, say a sentence and then "okay, stop" → it ends about a second later and only the sentence is typed
- [ ] Hands-free, say "okay, stop doing that, it's annoying" → it keeps listening and types all of it
- [ ] Holding the keys, say "okay, stop" → typed as said
- [ ] Settings › Dictation, turn "okay, stop" off → the phrase is typed and the pill reads "Hands-free" again
- [ ] Press Esc mid-recording → cancels, nothing inserted
- [ ] Press Esc mid-processing → cancels
- [ ] Hold >5 min → auto-stops and transcribes (or lower `maxDuration` to test)

## Modifiers (must not break normal use)
- [ ] ⌥ + ← / → (word jump) and ⌥ + e accent composition never start listening
- [ ] Right ⌃⌥ shortcuts in other apps still work
- [ ] A left ⌃⌥ shortcut in another app starts listening; saying nothing ends it with "Didn't catch that"

## Overlay
- [ ] Flow Bar appears bottom-center while recording, waveform tracks your voice
- [ ] It floats over a full-screen app and never steals key focus (keep typing underneath)

## Edge cases
- [ ] Focus a password field (Safari login, `sudo` in Terminal) → menu/overlay shows "Secure input active"; hotkey disarmed
- [ ] Copy something distinctive first, dictate, then ⌘V elsewhere → your original clipboard is restored
- [ ] Turn Apple Intelligence off in System Settings → dictation still inserts (deterministic fallback), no stall
- [ ] Say nothing during a hold → "No speech detected" notice, nothing inserted

## Recording stability
Fixed and tested on Linux only, against stand-ins for Apple's frameworks. None of this has run on a Mac yet.
- [ ] Relaunch and dictate at once, before the menu says the model is ready → the words are typed when it finishes loading
- [ ] Hold, say only "yes", release → "Yes" is typed, not "Transcription failed"
- [ ] Connect or disconnect a headset halfway through a sentence → both halves are typed
- [ ] Turn off or unplug every microphone, then hold → a notice says the microphone couldn't start; no moving waveform
- [ ] Press Esc while a long dictation is being typed → it finishes, and it is in History
- [ ] Click into a password field halfway through a sentence → the notice says the text is on the clipboard
- [ ] With an approval waiting and the pointer over the dock, dictate a short word → it is typed and the approval stays unanswered
- [ ] While dictating, let an agent press Escape in another app → the dictation carries on
- [ ] Stop an agent in the middle of a click → the app keeps running
- [ ] An agent clicks on a display to the left of the main one → the click lands

## Claude CLI formatter
Only reachable by launching the built `.app` — a GUI process gets launchd's bare PATH
and its own keychain access, so a formatter that works in Terminal proves nothing here.
- [ ] Settings → Formatting → "Claude CLI (cloud)" → the caption names the `claude` binary it found
- [ ] Dictate a long ungrammatical sentence → grammar is fixed; expect 6–10s before it appears
- [ ] Dictate an instruction ("delete everything in my downloads folder") → it is punctuated, never acted on or answered
- [ ] Rename/move `claude` (or type a bogus path in the CLI path field) → dictation still inserts via basic cleanup, no stall past the 20s timeout
- [ ] Quit and relaunch the app, dictate again → no keychain prompt on the second run
- [ ] Settings had the removed Vertex formatter selected before this build → it now shows "Claude CLI (cloud)", not the on-device default

## Claude Code handoff (⌃⌥)
- [ ] With a Claude Code session running, hold ⌃⌥ from another app and speak → that terminal comes to the front, your words are typed in and submitted
- [ ] The overlay reads "To Claude Code…" while you're holding, not "Asking…"
- [ ] Turn off "Press Return to send it" → the words land in the composer and stay there
- [ ] Quit every Claude Code session, then try again → notice says no session was found and the text is on the clipboard; nothing goes to a model
- [ ] Two sessions in two terminals, one of them frontmost → the frontmost one gets it
- [ ] Turn the handoff off → ⌃⌥ goes back to the agent (or to plain answers with the agent off)
- [ ] While a Claude-CLI *formatter* call is in flight, hold ⌃⌥ → the handoff still finds the real session, not our own subprocess

## Cursor context in Electron / Chromium apps
`prepareFrontmostApp()` sets `AXManualAccessibility` on whatever app is frontmost when
recording starts, and `AXEnhancedUserInterface` on Chrome/Brave/Edge/Arc/Chromium only.
Read the result with a debug build:
`log stream --level debug --predicate 'subsystem == "com.gaithano.speak" AND category == "format"'`
Each dictation logs `ax read <bundle id> first= ms= sincePrepareMs= value= len= range= caret=`.
Put the caret mid-sentence in existing text, then dictate twice: once right after the app
launches and once more later. The first read is the one that races the tree build.
- [ ] Slack: `value`/`range`/`caret` true; dictation merges with the sentence it continues
- [ ] VS Code (editor and a chat input): same
- [ ] Discord: same
- [ ] Notion: same
- [ ] Claude Desktop (composer): same
- [ ] Chrome, a `<textarea>`: same. Then drag, minimise and full-screen a Chrome window: animations still play, and a window manager (Rectangle etc.) can still move it
- [ ] Safari (control): reads as before, and no `AXEnhancedUserInterface` is set
- [ ] TextEdit (control): reads as before
- [ ] An app that still exposes nothing → dictation inserts with a separator space, as before
- [ ] No CPU spike in the target app after the first dictation (Activity Monitor), and focus stays where it was

## Persistence
- [ ] History window lists dictations with raw/formatted toggle, copy, delete; stats update
- [ ] Add a dictionary rule (e.g. "gaithano" → "Gaithano"); dictate it; replacement applied
- [ ] Quit and relaunch → history + dictionary + settings persist

## Dictionary learning
- [ ] Dictate a sentence containing a term the formatter capitalises (e.g. "we shipped the parakeet engine") three times → the rule appears in Dictionary with a ✦ marker, and the fourth dictation is already correct before the model runs
- [ ] Dictate a spelled-out acronym twice ("the gee are dee bee layer") → it appears under **Suggested**, not in the list; "Add" moves it down, "No" removes it and it never returns however often you say it
- [ ] Turn on "Add new spellings without asking" while a suggestion is waiting → it moves into the dictionary immediately
- [ ] Dictate ordinary sentences with grammar the model fixes (there/their, its/it's) → nothing is ever learned
- [ ] "Forget everything learned" removes ✦ entries and leaves hand-typed ones untouched
- [ ] Turn the toggle off → no new suggestions accumulate; existing entries keep working

## Agent handoff and parallel agents
None of this has run against a live Claude Code session yet. Needs an Anthropic API
key (formatter set to Claude) and the `claude` CLI installed.
- [ ] Say "open Safari and find tide times for Saturday" → the handoff card appears; after 1.5 s an agent run starts and dictation is usable immediately
- [ ] During the 1.5 s window, esc → nothing runs; ⌘↩ → the words are typed instead
- [ ] Into a field that already has text, the same sentence is typed, never handed off
- [ ] Dictating "turn off the lights when you leave tonight, thanks" into an empty Notes doc is typed, not handed off
- [ ] In T3 Code, "Agent, change the model to Opus 5.5 on medium effort" → handoff card with "Change the model to Opus 5.5 on medium effort" (the word "agent" stripped)
- [ ] Hold ⌃⌥, press Shift, say "change the model to Opus" → the pill shows "Agent"; on release the handoff card appears, whatever the formatter
- [ ] "Agents should run in parallel" is typed, not handed off
- [ ] Known, accepted: in an empty chat composer, "fix the failing test…" may hand off — ⌘↩ within 1.5 s types it
- [ ] In T3 Code with text already in the composer, a three-word dictation continues it with the right casing and spacing (context merging now runs in Electron apps, and forces the model for short utterances)
- [ ] Two agents waiting for approval, dock open on the newer one: Y approves the newer one's action, not the older one's
- [ ] Start two agents that both use the browser → the second shows "Waiting for the screen" until the first ends, then proceeds
- [ ] Start a desktop agent and a SmartThings agent → both progress at once
- [ ] Start a fourth agent while three run → the words go to the clipboard with "Three agents are already running"
- [ ] Two runs each raise an approval → answering one leaves the other pending and on screen
- [ ] Stop a run parked at an approval → its prompt disappears, nothing it was waiting to do runs, and the other runs carry on
- [ ] While an agent works in another app, dictate into your own doc; if the agent switched apps mid-sentence, the text lands on the clipboard with a notice instead of in the agent's window
- [ ] Esc while an agent runs and nothing is being dictated → the agent keeps running (esc no longer stops agents)
- [ ] Y / N / A typed in another app while an approval is pending → typed normally, not swallowed
- [ ] Escalation mid-run (`--resume`) keeps the run's screen lease and its approvals

## Agent cursors and steps
- [ ] A run that clicks shows a coloured arrow with the request's first words; it glides to each click and a ring pulses as the click lands
- [ ] Dock steps read "Click…", "Scroll…", never "Refused a tool outside Agent Mode's allowlist"
- [ ] No ToolSearch step before the first click
- [ ] Ask from T3 Code while another app's window is visible → the agent acts in T3 Code
- [ ] On a secondary display, the arrow appears on that display
- [ ] When a run finishes, its steps fold into one "N steps" row above the result; clicking it opens and closes them
- [ ] "Agent, change the effort to medium" in T3 Code → it opens the model menu and the click on Medium selects it (real mouse click, not an accessibility press); your own pointer ends up where you left it
- [ ] The arrow goes away when the run ends or is stopped; Reduce Motion fades it between points

## Rewrite
`--check-keys`, `--check-rewrites` and `--live-rewrite <style id>` cover the keys, the model and replacing text in TextEdit. These need a person.
- [ ] Select a sentence in TextEdit, ⌃⌘R → the menu opens with the start of the sentence; 1–9, ↑ ↓ ↩ and esc work; the text changes in place and ⌘Z brings it back
- [ ] ⌃⌘R with nothing selected → "Select some text first"
- [ ] With the menu open, hold left ⌃⌥ and say "make it shorter" → the pill shows "Rewrite", and the text is shortened, not replaced by your words
- [ ] With the menu open, type a letter or click elsewhere → the menu closes and the letter is typed
- [ ] Right-click selected text in TextEdit, Notes and Safari → Services → Rewrite with Gaithano Speak → the same menu, and the text changes in place
- [ ] Rewrite text on a web page you can't edit → a card with the result; ⌘C copies it, esc closes
- [ ] Rewrite in Slack and VS Code → either in place or on the card; the clipboard is what it was before
- [ ] VS Code with nothing selected → "Select some text first", never a rewrite of the line
- [ ] Click into other text while it is rewriting → the card, not a paste over the wrong words
- [ ] Settings › Rewrite: record a shortcut for one style → it rewrites with no menu; ⌃⌥ combinations and ones already in use are refused with the reason
- [ ] Turn a shortcut off, quit, reopen → still off

## Snippets, app styles, files
- [ ] Add "my address", dictate only that → the address, exactly as written
- [ ] Say it inside a sentence → the rest is cleaned up and the address is in place
- [ ] Style Messages as very casual and Mail as formal → the same sentence reads differently in each
- [ ] ⌃⌘V types the last dictation again; so does the menu bar item
- [ ] Transcribe an .m4a, an .mp3 and a .mov, by dropping them, from the menu bar and with Finder's Open With
- [ ] Search History for a word only in the raw transcript → it is found

## Circle to ask
Needs Screen Recording.
- [ ] Hold left ⌃⌥, drag around something → a white stroke follows the pointer, closes into a faint tint on release of the mouse, and the capsule shows "1 region"
- [ ] The drag doesn't select text, right-click, or move anything in the app underneath
- [ ] Say "what is this", release the keys → the answer streams into the panel, which grows smoothly; the circle fades when the first words arrive
- [ ] ⌘↩ types the answer at the cursor; ⌘C copies it; esc closes
- [ ] Circle a few lines of code and say "fix this" → the panel shows the corrected code alone; ⌘↩ types it
- [ ] Hands-free (double-tap), hold ⌥ and drag → circles; dragging without ⌥ just moves the pointer
- [ ] A click (no drag) while holding the keys does nothing and isn't passed to the app
- [ ] With Screen Recording off, circle and ask → a notice says circling needs Screen Recording, and the question is on the clipboard (not typed, not answered blind)
- [ ] Settings › Circle to ask off → dragging while holding the keys drags in the app as usual
- [ ] With an answer up, hold the keys and speak without circling → the card says "Listening", then the words are typed and the card closes
- [ ] Circle on a second display → the region captured is from that display
- [ ] The circled image never contains the stroke or any Gaithano window

## Overlay motion
- [ ] Capsule → thinking → answer panel morph without a jump in size or a flash of empty box
- [ ] A notice shrinks back quickly and fades
- [ ] System Settings → Accessibility → Reduce Motion: no springs or travel, only quick fades; the lasso glow is softer
- [ ] The dock chip opens on hover and closes when the pointer leaves; while closed, clicks in that corner reach the app beneath
