# ContextScribe - Reality Check

**Last Updated:** 2026-12-08

## Status
Alpha-quality but end-to-end dictation is present: Fn hold/double-tap → record → transcribe/refine → atomic paste with HUD feedback. Recording has been fragile; avoid risky refactors in the audio path.

## Current Implementation (what the code actually does)
- **App shell:** NSStatusItem menu bar app (`ContextScribeApp.swift`) with a still-static status icon, a Start/Stop Dictation menu item that tracks recording state, plus Settings / Quit, Fn hold-to-record + double-tap toggle, and a floating HUD near the cursor that shows recording/processing/success/error and allows mode override selection.
- **Dictation pipeline:** `DictationCoordinator` orchestrates recording via `AudioEngineService` (16kHz mono WAV/PCM), polls levels for the HUD waveform, and uses `AudioLevelMonitor` for inactivity handling (prompt after ~30s silence, stop after ~40s). The safety-timeout slider is wired: the coordinator pushes its value into `AudioLevelMonitor.setSafetyTimeout`, and 0 disables the timeout ("No Limit").
- **Accumulation mode:** Triple-tap Fn (or the menu toggle) enables accumulation via `AccumulationManager`; while active, refined dictations collect in a buffer instead of pasting immediately, and the buffer can be released to the clipboard as a single block.
- **Context & modes:** `ContextManagerService` collects (optionally) clipboard, window title, app name, and bundle ID; clipboard is truncated to the configured max (default 5000). `ModeManager` holds built-in Standard/Email/Code/Chat plus custom modes, used for prompt rules and HUD override.
- **Local mode:** `useLocalTranscription` (off by default; menu "Transcribe Locally (Nano)") routes ASR to `LocalTranscriptionService`, which keeps a helper (`uv run --script Resources/local_transcribe.py --serve`, JSON lines over stdin/stdout) running Cohere Transcribe 2 Nano on MLX in clean mode. `DictationCoordinator.startRecording` calls `prepare()` so the model loads while the user speaks; the helper exits after `AppConfig.Local.idleTimeout` (600 s) idle or when the app quits (stdin EOF), and restarts on demand (cold ~0.8 s, warm ~0.1 s). Nano takes no vocabulary/prompt (its `<|startofcontext|>` slot made results worse), so `localPostProcessing` (menu "AI Cleanup", default on) sends the text, never audio, through `refine()` with `refinementModel`; off = paste Nano text as is. Local mode never uses the fallback provider. Live preview (local): every 0.5 s `performLocalPartialTranscription` sends `{"live": <recording filename>}` with the path of the WAV still being written (no copy; the helper parses PCM past stale RIFF sizes). The helper commits audio at pauses ≥0.8 s (energy VAD, after Simon Willison's live mode; forced cut at the quietest frame after 20 s) and re-transcribes only the open phrase (~0.1 s). Previews return "" until the model is loaded, so they never queue behind startup; the final transcript is still a full-file pass. End-to-end test: `CONTEXTSCRIBE_LOCAL_ASR_TEST=1 swift test --filter LocalTranscription`.
- **AI calls:** `TranscriptionService` hits `audio/transcriptions` (default `gpt-transcribe`, user-configurable) then `chat/completions` with `AppConfig.systemPrompt`; the default refinement model is `gemini-2.5-flash-lite` (user-configurable), which also enables a single-pass audio+refinement path. API key is stored/retrieved via `KeychainService`. Refinement falls back to raw text on API errors.
- **Model request tuning:** `TranscriptionService.reasoningEffort(for:)` sends `minimal` for Gemini 3+ (unset, gemini-3-flash-preview took 4–10 s per clip vs ~1.2 s), `none` for gpt-6-*, `low` for gpt-5-*; gpt-5/6 use `max_completion_tokens`. Two-step default ASR is `gpt-transcribe` (whisper-1 retires 2027-02-26; stored retired models are migrated on load), and the custom vocabulary is sent as `keywords[]` to gpt-transcribe.
- **Injection & UX:** `InjectionService` performs atomic clipboard backup → Cmd+V paste → restore with a configurable paste delay. HUD auto-hides after success/error. Usage stats (audio seconds, request count) update from the coordinator and persist via `UserDefaults`.
- **Settings UI:** Tabs for Dictation (language and input device picker), Modes (full `ModeConfiguration` editor + bundle ID associations), Account & API (key entry, model picker, usage stats), Context & Privacy (context enable toggle, safety timeout slider, allowed data source toggles, clipboard limit), General (launch at login via `SMAppService`, hotkey display, HUD toggle, reset), and Debugging (enable flag + live log viewer).

## TODO / Gaps
- The status-bar icon itself still does not change with recording/processing state; only the menu item text (Start/Stop Dictation) reflects state.
- Launch-at-login uses `SMAppService.mainApp` only; if a helper target is required, add it and adjust entitlements.

## Build Notes
- `#Preview` macros need the full Xcode toolchain; `build.sh` sets `DEVELOPER_DIR` to Xcode when `xcode-select` points at the Command Line Tools. For `swift build`/`swift test`, prefix `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- `build.sh` strips the restricted `com.apple.developer.login-item` entitlement for every signature; with it and no provisioning profile, macOS SIGKILLs the app at launch.

## File Pointers
- App lifecycle and hotkey/HUD wiring: `ContextScribe/App/ContextScribeApp.swift`
- Services: `ContextScribe/Services/*.swift` (audio engine, context, transcription/refinement, injection, permissions, launch at login)
- Models & modes: `ContextScribe/Models/*.swift` (AppConfig, ModeConfiguration/ModeManager, ContextData, DictationProfile, DebugLog)
- UI: `ContextScribe/Views/*.swift` (Settings + Modes editor, FloatingHUD)
- Tests: `ContextScribeTests/*.swift`
