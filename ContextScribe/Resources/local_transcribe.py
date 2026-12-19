# /// script
# requires-python = ">=3.11"
# dependencies = ["mlx-audio==0.6.10", "numpy"]
# ///
"""Offline transcription for ContextScribe's local mode.

Runs Cohere Transcribe 2 Nano on Apple silicon through mlx-audio. "clean" mode
removes fillers and repetitions, so the text can be pasted without an LLM pass.

    uv run --script local_transcribe.py recording.wav --language en   # one-shot
    uv run --script local_transcribe.py --warmup    # install deps, download model
    uv run --script local_transcribe.py --serve --idle-timeout 600

--serve keeps the model loaded and reads one JSON request per stdin line,
{"audio": path, "language": "en", "mode": "clean"}, answering one JSON line on
stdout, {"text": ...} or {"error": ...}. It prints {"ready": true} once loaded and
exits on stdin EOF (the app quit) or after --idle-timeout seconds without requests.

Adding "live": "<session id>" asks for a preview of a recording that is still being
written. The helper reads the 16 kHz PCM16 WAV as it grows, commits audio up to each
pause (transcribed once), and re-transcribes only the phrase in progress, so each
update stays fast however long the dictation runs. This follows Simon Willison's
live mode for Cohere Transcribe 2 (https://simonwillison.net/2026/Dec/7/transcribe-2/).

A request with "final": "<session id>" for the finished recording reuses that live
session: committed phrases are kept and only the audio after the last commit is
transcribed. Without a matching session it falls back to a full pass. The reply adds
"reused_live": true or false.

The first run downloads about 0.9 GB into the Hugging Face cache.
"""

import argparse
import json
import os
import select
import sys

import numpy as np

DEFAULT_MODEL = "CohereLabs/cohere-transcribe-2.0-nano"
SUPPORTED_LANGUAGES = {
    "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh",
}


def model_is_cached(model_id: str) -> bool:
    try:
        from huggingface_hub import try_to_load_from_cache
    except ImportError:
        return False
    return isinstance(try_to_load_from_cache(model_id, "config.json"), str)


def transcribe(model, audio: str, language: str, mode: str) -> str:
    lang = (language or "en").split("-")[0].lower()
    lang = lang if lang in SUPPORTED_LANGUAGES else "auto"
    kwargs = {} if isinstance(audio, str) else {"sample_rate": SAMPLE_RATE}
    return model.generate(audio, language=lang, transcript_mode=mode, **kwargs).text.strip()


SAMPLE_RATE = 16_000
FRAME = 480              # 30 ms VAD frames
COMMIT_PAUSE = 0.8       # seconds of silence after which the phrase before it is committed
MIN_SPEECH = 0.25        # seconds of speech needed before a segment is transcribed
FORCE_AFTER = 20.0       # commit anyway when nobody pauses for this long ...
FORCE_WINDOW = (14.0, 19.0)  # ... cutting at the quietest frame in this window


def read_growing_wav(path: str):
    """PCM16 mono 16 kHz samples from a WAV that may still be written (its sizes stale)."""
    with open(path, "rb") as f:
        data = f.read()
    if data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise ValueError("not a WAV file")
    pos, fmt_ok = 12, False
    while pos + 8 <= len(data):
        cid, size = data[pos:pos + 4], int.from_bytes(data[pos + 4:pos + 8], "little")
        if cid == b"fmt ":
            tag, channels, rate = (int.from_bytes(data[pos + 8 + a:pos + 8 + b], "little")
                                   for a, b in ((0, 2), (2, 4), (4, 8)))
            bits = int.from_bytes(data[pos + 22:pos + 24], "little")
            fmt_ok = (tag, channels, rate, bits) == (1, 1, SAMPLE_RATE, 16)
        elif cid == b"data":
            if not fmt_ok:
                raise ValueError("expected 16 kHz mono PCM16")
            body = data[pos + 8:]
            body = body[:len(body) // 2 * 2]
            return np.frombuffer(body, "<i2").astype(np.float32) / 32768.0
        pos += 8 + size + (size & 1)
    return np.zeros(0, np.float32)


def join_text(a: str, b: str) -> str:
    return f"{a} {b}".strip() if a and b else (a or b)


class LiveSession:
    """Incremental transcript of one growing recording."""

    def __init__(self, session_id: str):
        self.id = session_id
        self.done = 0        # samples already committed
        self.text = ""       # committed transcript

    def update(self, model, samples, language, mode) -> str:
        rms = np.sqrt(np.mean(samples[:len(samples) // FRAME * FRAME].reshape(-1, FRAME) ** 2, axis=1)) \
            if len(samples) >= FRAME else np.zeros(0)
        threshold = max(0.006, float(np.percentile(rms, 10)) * 3) if len(rms) else 0.006
        first = self.done // FRAME
        speech = rms[first:] > threshold
        cut = self._pause_cut(speech) or self._forced_cut(rms[first:], speech)
        if cut:
            end = self.done + cut * FRAME
            if speech[:cut].sum() * FRAME >= MIN_SPEECH * SAMPLE_RATE:
                self.text = join_text(self.text, transcribe(model, samples[self.done:end], language, mode))
            self.done = end
            speech = speech[cut:]
        if speech.sum() * FRAME < MIN_SPEECH * SAMPLE_RATE:
            return self.text
        return join_text(self.text, transcribe(model, samples[self.done:], language, mode))

    @staticmethod
    def _pause_cut(speech):
        """Frame index inside the last pause long enough to end a phrase, if any."""
        need = int(COMMIT_PAUSE * SAMPLE_RATE / FRAME)
        cut, run, spoken = None, 0, 0
        for i, is_speech in enumerate(speech):
            if is_speech:
                run, spoken = 0, spoken + 1
            else:
                run += 1
                if run == need and spoken:
                    cut = i - need // 2  # keep some trailing silence with the phrase
        return cut

    @staticmethod
    def _forced_cut(rms, speech):
        if len(speech) * FRAME < FORCE_AFTER * SAMPLE_RATE:
            return None
        lo, hi = (int(t * SAMPLE_RATE / FRAME) for t in FORCE_WINDOW)
        return lo + int(np.argmin(rms[lo:hi]))


def reply(obj) -> None:
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def serve(model, idle_timeout: float) -> int:
    reply({"ready": True})
    live = None
    for line in request_lines(sys.stdin.fileno(), idle_timeout):
        if not line.strip():
            continue
        try:
            req = json.loads(line)
            language, mode = req.get("language", "en"), req.get("mode", "clean")
            if req.get("live"):
                if live is None or live.id != req["live"]:
                    live = LiveSession(req["live"])
                reply({"text": live.update(model, read_growing_wav(req["audio"]), language, mode)})
            elif req.get("final") and live is not None and live.id == req["final"]:
                # The live preview already holds this recording's phrases up to the last
                # pause: transcribe only the rest, so finishing no longer grows with length.
                session, live = live, None
                reply({"text": session.update(model, read_growing_wav(req["audio"]), language, mode),
                       "reused_live": True})
            else:
                live = None
                result = {"text": transcribe(model, req["audio"], language, mode)}
                if req.get("final"):
                    result["reused_live"] = False
                reply(result)
        except Exception as exc:  # keep serving after a bad request
            reply({"error": f"{type(exc).__name__}: {exc}"})
    return 0


def request_lines(fd: int, idle_timeout: float):
    """Yield request lines from a raw descriptor. Buffered readers (sys.stdin) can pull two
    requests into memory at once, and select() would then wait on an empty pipe while the
    second request sits unanswered. Stops on EOF (app quit) or when idle (frees memory)."""
    buffer = b""
    while True:
        while b"\n" in buffer:
            line, buffer = buffer.split(b"\n", 1)
            yield line.decode("utf-8", "replace")
        readable, _, _ = select.select([fd], [], [], idle_timeout)
        if not readable:
            return
        chunk = os.read(fd, 65536)
        if not chunk:
            return
        buffer += chunk


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("audio", nargs="?")
    parser.add_argument("--language", default="en")
    parser.add_argument("--mode", choices=["clean", "verbatim"], default="clean")
    parser.add_argument("--model", default=DEFAULT_MODEL)
    parser.add_argument("--warmup", action="store_true")
    parser.add_argument("--serve", action="store_true")
    parser.add_argument("--idle-timeout", type=float, default=600)
    args = parser.parse_args()

    # Skip the Hub round trip once the model is cached; it makes loading faster
    # and lets local mode work without a network connection. Warm-up stays online so
    # it can finish an interrupted download.
    if not args.warmup and model_is_cached(args.model):
        os.environ["HF_HUB_OFFLINE"] = "1"

    from mlx_audio.stt import load

    model = load(args.model)
    if args.warmup:
        print("ready")
        return 0
    if args.serve:
        return serve(model, args.idle_timeout)
    if not args.audio:
        parser.error("audio path required")
    sys.stdout.write(transcribe(model, args.audio, args.language, args.mode))
    return 0


if __name__ == "__main__":
    sys.exit(main())
