#!/usr/bin/env python
"""
Resident Qwen3-TTS sidecar for Gaithano Speak.

Reads one JSON job per line on stdin, streams the audio back as short WAV chunks
(one JSON reply per chunk, then a "done" reply) on a private copy of stdout, and
keeps the model in memory between jobs. {"command": "cancel"} stops the job in
progress at the next chunk.

## Why a server and not a script

Measured on this machine: importing mlx-audio and loading
Qwen3-TTS-12Hz-1.7B-CustomVoice takes ~13s, after which generation runs at about
1x realtime (a 4.4s answer takes 4.5s to synthesise). Spawning a process per
utterance would therefore put a 13s floor under every spoken answer — longer than
the answer itself, and longer than the model call that produced it.

So the process outlives the utterance. This is the same bargain
`FoundationModelFormatter.prewarm()` already makes on the dictation path: hold the
weights resident and pay the load once, at a moment nobody is waiting.

## stdout is not the protocol channel

mlx-audio prints straight to stdout — "Initialized encoder codebooks", the
speech-tokenizer path, tqdm bars — and none of it is ours. Any handshake sharing
that channel gets corrupted by the first load.

So fd 1 is duplicated to a private fd before anything is imported, and the real
stdout is then pointed at stderr. Replies go to the duplicate; every library that
thinks it is printing to stdout lands harmlessly in the app's log instead. This is
the same hazard the sibling `tts_qwen.py` sidesteps by writing results to a file,
solved in the way a long-lived process needs.
"""
import json
import os
import sys

# Do this FIRST, before any import that might print.
_PROTOCOL_FD = os.dup(1)
os.dup2(2, 1)
sys.stdout = sys.stderr

import warnings

warnings.filterwarnings("ignore")


def reply(payload):
    """Write one JSON object to the private channel and flush it."""
    os.write(_PROTOCOL_FD, (json.dumps(payload) + "\n").encode("utf-8"))


def log(message):
    print(f"qwen-tts: {message}", file=sys.stderr, flush=True)


# Lowercase, and matched exactly — anything else fails deep inside generation
# rather than at the call. Kept in step with `SpeechVoice` on the Swift side.
SPEAKERS = {
    "serena", "vivian", "uncle_fu", "ryan", "aiden",
    "ono_anna", "sohee", "eric", "dylan",
}

CUSTOM_VOICE = "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-bf16"
SAMPLE_RATE = 24000

# Seconds of audio per streamed chunk. Measured: at 1.0 the first audio arrives in
# ~0.9s and generation stays ahead of playback; at 2.0 and 3.0 the chunk decode
# overhead put generation behind realtime and playback stalled for 5-6s per answer.
STREAMING_INTERVAL = 1.0


def token_budget(text):
    """How many 12Hz codec tokens this text may produce before generation is cut.

    The library default is 4096 tokens, about 5.7 minutes of audio, and this
    mlx-audio no longer derives a cap from the text. When the model misses its end
    token it keeps going for all of them, and what comes out is laughing and
    babbling in no language. Measured: prose runs ~1 token per character, digits
    ~2.5 ("In 2026, version 3.14.2 shipped on 12/06." is 105 tokens), so digits
    get their own allowance. The cap is ~1.5-2x a normal reading: a runaway now
    ends in seconds instead of minutes.
    """
    digits = sum(c.isdigit() for c in text)
    return 48 + int(1.5 * len(text)) + 4 * digits


# Every job older than this is cancelled. A job carries the app's `generation`
# and a cancel carries the new one, so a cancel that arrives before the job it
# kills (the app writes it at once, the job waits for the model to load) still
# kills it. Written by the reader thread, read by the main loop; an int swap.
cancelled_below = 0


def read_jobs(jobs):
    """Read stdin on its own thread, so a cancel lands mid-generation.

    The main loop is busy generating while the user moves on; if stdin were only
    read between jobs, a stop would wait for the old answer to finish synthesising.
    """
    global cancelled_below
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            job = json.loads(line)
        except json.JSONDecodeError as exc:
            jobs.put({"bad": str(exc)})
            continue
        command = job.get("command")
        if command == "cancel":
            cancelled_below = max(cancelled_below, job.get("generation", 0))
        elif command == "quit":
            break
        else:
            jobs.put(job)
    jobs.put(None)


def main():
    try:
        import queue
        import threading
        import numpy as np
        import soundfile as sf
        from mlx_audio.tts.utils import load_model
    except Exception as exc:  # noqa: BLE001 - the app needs the reason, not a trace
        reply({"ok": False, "fatal": True,
               "error": f"missing Python dependency: {exc}"})
        return 1

    try:
        log(f"loading {CUSTOM_VOICE}")
        model = load_model(CUSTOM_VOICE)
    except Exception as exc:  # noqa: BLE001
        reply({"ok": False, "fatal": True, "error": f"could not load the model: {exc}"})
        return 1

    # The first generation compiles kernels and is ~2s slower than every later one.
    # Pay that now, while the user is still talking, not on their first answer.
    try:
        for _ in model.generate_custom_voice(
                text="Ready.", speaker="ryan", language="auto",
                max_tokens=token_budget("Ready."),
                stream=True, streaming_interval=STREAMING_INTERVAL):
            pass
    except Exception as exc:  # noqa: BLE001 - a failed warm-up only costs speed
        log(f"warm-up failed: {exc}")

    log("ready")
    reply({"ok": True, "ready": True})

    jobs = queue.Queue()
    threading.Thread(target=read_jobs, args=(jobs,), daemon=True).start()

    # Every job gets exactly one reply with "done", after zero or more "chunk"
    # replies, so the app always knows when a job is over.
    while (job := jobs.get()) is not None:
        if "bad" in job:
            reply({"ok": False, "done": True, "error": f"bad job: {job['bad']}"})
            continue

        text = (job.get("text") or "").strip()
        out = job.get("out")
        voice = (job.get("voice") or "ryan").strip().lower()
        if not text or not out:
            reply({"ok": False, "done": True, "error": "job needs both 'text' and 'out'"})
            continue
        if voice not in SPEAKERS:
            reply({"ok": False, "done": True, "error": f"unknown voice '{voice}'"})
            continue
        generation = job.get("generation", 0)
        cancelled = lambda: generation < cancelled_below  # noqa: E731
        if cancelled():
            reply({"ok": True, "done": True, "cancelled": True})
            continue

        try:
            budget = token_budget(text)
            seconds = 0.0
            chunks = model.generate_custom_voice(
                text=text, speaker=voice, language=job.get("language", "English"),
                max_tokens=budget,
                stream=True, streaming_interval=STREAMING_INTERVAL)
            for index, result in enumerate(chunks):
                if cancelled():
                    break
                rate = getattr(result, "sample_rate", SAMPLE_RATE)
                path = f"{out}-{index}.wav"
                sf.write(path, np.array(result.audio), rate)
                seconds += result.samples / rate
                reply({"ok": True, "chunk": path})
            if seconds * 12 >= budget - 12:
                # Either a runaway was cut short or a real sentence was clipped;
                # the log is the only place the difference can be told.
                log(f"hit the token budget ({budget}) on {len(text)} chars")
            reply({"ok": True, "done": True, "cancelled": cancelled()})
        except Exception as exc:  # noqa: BLE001
            # One bad utterance must not take the server down: the model is still
            # loaded and the next answer should still be speakable.
            log(f"generation failed: {exc}")
            reply({"ok": False, "done": True, "error": str(exc)})

    log("shutting down")
    return 0


if __name__ == "__main__":
    sys.exit(main())
