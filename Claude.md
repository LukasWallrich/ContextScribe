# ContextScribe

macOS menu-bar dictation app (SwiftPM): hold or double-tap a hotkey (Fn and ⌃⌘ by default; modifier-only chords, set in Settings) → record → transcribe and refine with context → paste.

## Testing the recording path
Unit tests do not exercise real capture. After changing `AudioEngineService`, `AudioFileWriter` or `AudioLevelMonitor`, test in the built app: hold and latched recordings, cancel, a recording over a minute, and switching or unplugging the input device mid-recording.

## Routing
`DictationCoordinator.processRecording` picks one route per dictation:
- **One-pass**: audio plus prompt in a single `chat/completions` call (Gemini and OpenAI `gpt-audio-*` models; `shouldUseSinglePass`).
- **Two-step**: `audio/transcriptions` (default `gpt-transcribe`; custom vocabulary goes as `keywords[]`), then `TranscriptionService.refine()` with `AppConfig.systemPrompt`. Refinement errors fall back to the raw text.
- **Local**: Cohere Transcribe 2 Nano on-device (below), then optionally `refine()`. Local mode never uses the fallback provider, so audio stays on the Mac.

## Settings plumbing
A new setting touches three places: its default in `AppConfig.StateDefaults`; `AppState` (`@Published` property, `loadSettings`, `saveSettings`, `resetToDefaults`); and, if the dictation pipeline reads it, `AppDelegate.syncSettings(from:to:)`, which runs at startup and on every settings change. When a model is retired, add it to `AppConfig.API.retiredTranscriptionModels` / `retiredRefinementModels` so stored choices migrate on load.

## Model request tuning
`TranscriptionService.reasoningEffort(for:)` sends `minimal` for Gemini 3+ (without it, gemini-3-flash-preview took 4–10 s per clip instead of ~1.2 s), `none` for gpt-6-*, `low` for gpt-5-*. gpt-5/6 need `max_completion_tokens`. Gemini 3.7/3.8 Flash reject `minimal`, so they are not offered. Default refinement and one-pass model: `gemini-3-flash-preview` (gemini-2.5-flash-lite is retired).

## Prompt
`AppConfig.systemPrompt` tells the model the input is dictation, not a message to it, lists the only permitted changes, then the active mode's rules (which replace the defaults) and the reference data. `refine()` sends the transcript inside `<transcript>` tags. Before changing the prompt, compare models on dictated questions, emails that need greeting/sign-off layout, and email replies with no sign-off: in 2026-12-18 tests the old prompt made gemini-3-flash-preview answer dictated questions 10/10 and skip email layout 10/10.

## Local mode
- `LocalTranscriptionService` keeps one helper running: `uv run --script Resources/local_transcribe.py --serve`, JSON lines over stdin/stdout, MLX, `transcript_mode="clean"`. `startRecording` calls `prepare()` so the model loads while the user speaks. The helper exits after `AppConfig.Local.idleTimeout` (600 s) or on stdin EOF (app quit) and restarts on demand: cold ~0.8 s, warm ~0.1 s.
- Nano accepts no vocabulary or prompt (its context slot made results worse), so `localPostProcessing` ("AI Cleanup", default on) sends the text, never audio, through `refine()`.
- Live preview: every 0.5 s the coordinator sends `{"live": <recording filename>}` with the path of the WAV still being written; the helper reads PCM past the stale RIFF sizes. It commits text at pauses ≥0.8 s (energy VAD, after Simon Willison's Transcribe 2 live mode; forced cut after 20 s) and re-transcribes only the open phrase. Previews return "" until the model is loaded.
- Final text: after stop the coordinator sends `{"final": <recording filename>}`; the helper keeps the live session's committed phrases and transcribes only the audio after the last commit (0.2–0.5 s however long the dictation, against 1.4–2.3 s for a full pass of 40 s). Without a matching session (preview off, helper restarted) it runs a full pass. The debug log records which (`Local Final Pass`). Joins sit in pauses, except forced cuts, which can split a sentence ("Table 2. Doesn't…"); AI Cleanup repairs that punctuation.

## Build and test
- `./build.sh` builds and signs `ContextScribe.app` in the repo root; `release.sh <version>` zips a release. `build.sh` selects the Xcode toolchain (`#Preview` macros fail under Command Line Tools) and strips the restricted `com.apple.developer.login-item` entitlement, without which macOS SIGKILLs the app at launch.
- Tests: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`. Add `CONTEXTSCRIBE_LOCAL_ASR_TEST=1` to run the real Nano model end to end (needs uv and the cached model).
