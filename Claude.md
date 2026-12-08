# ContextScribe

macOS menu-bar dictation app (SwiftPM): Fn hold or double-tap → record → transcribe and refine with context → paste.

## Guardrails
- Recording has been fragile. Treat `AudioEngineService` and `AudioFileWriter` as fixed infrastructure: build features on their existing API (e.g. read the recording file while it is written) and ask before changing the capture or conversion path.
- `README.md` and this file describe current behaviour. `TESTING.md`, `implementation-plan.md` and `fixes.md` are historical (early-2026 plans and checklists); read them for background only.

## Routing
`DictationCoordinator.processRecording` picks one route per dictation:
- **One-pass**: audio plus prompt in a single `chat/completions` call (Gemini audio models; `shouldUseSinglePass`).
- **Two-step**: `audio/transcriptions` (default `gpt-transcribe`; custom vocabulary goes as `keywords[]`), then `TranscriptionService.refine()` with `AppConfig.systemPrompt`. Refinement errors fall back to the raw text.
- **Local**: Cohere Transcribe 2 Nano on-device (below), then optionally `refine()`. Local mode never uses the fallback provider, so audio stays on the Mac.

## Settings plumbing
A new setting touches five places: `AppConfig.StateDefaults`; `AppState` (`@Published`, `loadSettings`, `saveSettings`); both coordinator sync blocks in `ContextScribeApp` (initial setup and the `objectWillChange` sink); and `SettingsView.resetSettings`. When a model is retired, add it to `AppConfig.API.retiredTranscriptionModels` / `retiredRefinementModels` so stored choices migrate on load.

## Model request tuning
`TranscriptionService.reasoningEffort(for:)` sends `minimal` for Gemini 3+ (without it, gemini-3-flash-preview took 4–10 s per clip instead of ~1.2 s), `none` for gpt-6-*, `low` for gpt-5-*. gpt-5/6 need `max_completion_tokens`. Default refinement model: `gemini-2.5-flash-lite`.

## Local mode
- `LocalTranscriptionService` keeps one helper running: `uv run --script Resources/local_transcribe.py --serve`, JSON lines over stdin/stdout, MLX, `transcript_mode="clean"`. `startRecording` calls `prepare()` so the model loads while the user speaks. The helper exits after `AppConfig.Local.idleTimeout` (600 s) or on stdin EOF (app quit) and restarts on demand: cold ~0.8 s, warm ~0.1 s.
- Nano accepts no vocabulary or prompt (its context slot made results worse), so `localPostProcessing` ("AI Cleanup", default on) sends the text, never audio, through `refine()`.
- Live preview: every 0.5 s the coordinator sends `{"live": <recording filename>}` with the path of the WAV still being written; the helper reads PCM past the stale RIFF sizes. It commits text at pauses ≥0.8 s (energy VAD, after Simon Willison's Transcribe 2 live mode; forced cut after 20 s) and re-transcribes only the open phrase. Previews return "" until the model is loaded, and the pasted text always comes from a full-file pass.

## Build and test
- `./build.sh` builds and signs `ContextScribe.app` in the repo root; `release.sh <version>` zips a release. `build.sh` selects the Xcode toolchain (`#Preview` macros fail under Command Line Tools) and strips the restricted `com.apple.developer.login-item` entitlement, without which macOS SIGKILLs the app at launch.
- Tests: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`. Add `CONTEXTSCRIBE_LOCAL_ASR_TEST=1` to run the real Nano model end to end (needs uv and the cached model).
