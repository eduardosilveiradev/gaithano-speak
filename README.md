# Gaithano Speak

Local-first, system-wide voice dictation for macOS — a Wispr Flow–style app that
runs entirely on your Mac. Hold left Control + left Option anywhere, speak, release, and polished text
is typed into whatever app you're in. No subscription.

Two things build on that one shortcut. Drag while you hold it to circle something on
screen, and your words become a question about what you circled, answered in a panel.
And if you have the Claude formatter set up with an API key, asking for something to
be done ("open Safari and find tide times for Saturday") can hand it to an agent that
works in the bottom-right corner while you keep dictating. To be sure, start with
"Agent, …" or press Shift while you hold the keys.

Select some text and press ⌃⌘R. Choose a rewrite to fix the grammar, shorten the
text or make it more formal. To give your own instructions, hold left Control and
left Option while the menu is open and say what to change. You can also right-click
the selection and choose Services → Rewrite with Gaithano Speak in apps that offer it.

- **Hands-free.** Double-tap the shortcut to talk without holding it, and say "okay, stop" when you're done. Those words aren't typed.
- **Rewrites.** Edit the six built-in rewrites, add your own or give any rewrite a keyboard shortcut.
- **Snippets.** Save your address under "my address", then say those words to type it.
- **App styles.** Choose a formal tone in Mail, a very casual one in Messages or basic cleanup without a model in Terminal.
- **File transcription.** Drop in an audio or video file to transcribe it on your Mac.
- **History.** Search your saved dictations or press ⌃⌘V to paste the most recent one again.
- **On-device STT** — NVIDIA Parakeet TDT v3 via [FluidAudio](https://github.com/FluidInference/FluidAudio) (CoreML/ANE).
- **On-device formatting** — Apple Intelligence (Foundation Models) cleans fillers, punctuation, and casing; falls back to deterministic cleanup when unavailable.
- **Private by default** — audio never leaves the machine, and with the default formatter neither does the text.

### What leaves your Mac

Two things can send your words off the machine, and both are choices you make:

- **Audio never leaves, ever.** Transcription is on-device, full stop.
- **Dictation text stays on-device unless you pick the Claude CLI formatter.**
  Choosing it in Settings → Formatting sends every utterance — in every app — to
  Anthropic to be punctuated, and the CLI keeps a copy of each one on disk under
  `~/.claude`. Expect two to five seconds per dictation, billed against your Claude
  plan's usage. The other three formatters never leave your Mac.
- **Rewriting follows your choice in Settings → Formatting.** With Claude, the text
  you rewrite goes to Anthropic. With a local server, it goes to that server. With
  Apple Intelligence or Basic cleanup selected, rewrites use Apple Intelligence on
  your Mac. Saved snippet text is inserted without sending it to the formatter.
- **Circling something sends only what you circled.** A question about a circled
  region sends your transcribed words, the image of that region (never the rest of the
  screen), any text you had selected, and the frontmost app's name. With the Claude
  formatter and an Anthropic API key it goes to Anthropic, using the formatter's model.
  Otherwise it goes to the
  provider picked in Settings → Circle to ask: Google with **Vertex AI**, Anthropic
  with the **Claude (claude CLI)** provider (which keeps a copy under `~/.claude`), or
  nowhere with the **local server** provider (LM Studio / Ollama). Circling needs the
  Screen Recording permission; nothing is captured until you draw.
- **Agents act on your behalf, and ask first.** A handoff runs Claude Code with a
  fixed set of tools for your desktop, Chrome and SmartThings. Anything sensitive
  (typing, purchases, deleting, locks) waits for your approval in the corner dock.
- **Reading answers aloud keeps everything local.** Speech is off by default. Turned
  on, it speaks answers and agents' results only, never your dictation. The Qwen3-TTS engine runs on your machine
  through MLX, and the macOS engine is the system's own voice; neither sends any
  text anywhere.

Vertex uses your existing gcloud credentials (`gcloud auth application-default
login`) — there's no API key to paste and no account with us. The Claude provider
uses whatever the `claude` CLI is already logged in as.

## Requirements
- Apple Silicon Mac, macOS 26+
- Xcode 26 (for the macOS 26 SDK)
- Optional, only for the Qwen3-TTS voice: a Python with `mlx-audio` installed. Point
  Settings → Speech at it, or leave the field blank to have the usual locations
  searched. The macOS voice needs nothing.

## Layout
- `Packages/SpeakCore/` — pure, unit-tested core: the dictation state machine, personal dictionary, deterministic cleanup, prompt builder, settings, and the GRDB persistence layer. **No AppKit/CoreML deps** — runs under `swift test` in ~0.02s.
- `GaithanoSpeak/` — the macOS app: audio capture, the global left Control + left Option hotkey and lasso, STT/formatter engines, text insertion, the floating overlay, menu bar, and settings/history/dictionary/onboarding UI.
- `Scripts/build-app.sh` — builds the executable and wraps it into a signed `.app`.
- `Scripts/verify-checklist.md` — the manual test matrix.

## Build & run
```bash
# Fast logic tests (no app build needed):
cd Packages/SpeakCore && swift test

# Build the app bundle:
Scripts/build-app.sh debug
open "build/Gaithano Speak.app"
```
First launch walks you through Microphone and Accessibility (plus Screen Recording,
optional, for circling) and the one-time model download. The app lives in the menu bar (no Dock icon).

## How it works
```
Hold left ⌃⌥ ─▶ AVAudioEngine capture ─▶ energy VAD trim
           ─▶ Parakeet transcription ─▶ dictionary pass
           ─▶ Foundation Model cleanup (fallback: deterministic)
           ─▶ paste/keystroke insertion into the focused app ─▶ saved to history
```
A pure `DictationStateMachine` (in `SpeakCore`) drives the whole flow; the
`RecordingCoordinator` executes its effects against the real subsystems. That
split is why the tricky parts — double-tap lock, modifier passthrough, the agent handoff window,
secure-input handling, cancel paths — are exhaustively unit-tested.

## Status
Version 1 doesn't yet support recording meetings with speaker names or transcribing
audio in the cloud.

## Licensing note
Parakeet model weights are CC-BY-4.0 (attribution in the About window). FluidAudio
is Apache-2.0.
