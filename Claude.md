# ContextScribe - Reality Check

**Last Updated:** 2026-07-12

## Status
Alpha-quality but end-to-end dictation is present: Fn hold/double-tap → record → transcribe/refine → atomic paste with HUD feedback. Recording has been fragile; avoid risky refactors in the audio path.

## Current Implementation (what the code actually does)
- **App shell:** NSStatusItem menu bar app (`ContextScribeApp.swift`) with a still-static status icon, a Start/Stop Dictation menu item that tracks recording state, plus Settings / Quit, Fn hold-to-record + double-tap toggle, and a floating HUD near the cursor that shows recording/processing/success/error and allows mode override selection.
- **Dictation pipeline:** `DictationCoordinator` orchestrates recording via `AudioEngineService` (16kHz mono WAV/PCM), polls levels for the HUD waveform, and uses `AudioLevelMonitor` for inactivity handling (prompt after ~30s silence, stop after ~40s). The safety-timeout slider is wired: the coordinator pushes its value into `AudioLevelMonitor.setSafetyTimeout`, and 0 disables the timeout ("No Limit").
- **Accumulation mode:** Triple-tap Fn (or the menu toggle) enables accumulation via `AccumulationManager`; while active, refined dictations collect in a buffer instead of pasting immediately, and the buffer can be released to the clipboard as a single block.
- **Context & modes:** `ContextManagerService` collects (optionally) clipboard, window title, app name, and bundle ID; clipboard is truncated to the configured max (default 5000). `ModeManager` holds built-in Standard/Email/Code/Chat plus custom modes, used for prompt rules and HUD override.
- **AI calls:** `TranscriptionService` hits `audio/transcriptions` (default `whisper-1`, user-configurable) then `chat/completions` with `AppConfig.systemPrompt`; the default refinement model is `gemini-2.5-flash-lite` (user-configurable), which also enables a single-pass audio+refinement path. API key is stored/retrieved via `KeychainService`. Refinement falls back to raw text on API errors.
- **Injection & UX:** `InjectionService` performs atomic clipboard backup → Cmd+V paste → restore with a configurable paste delay. HUD auto-hides after success/error. Usage stats (audio seconds, request count) update from the coordinator and persist via `UserDefaults`.
- **Settings UI:** Tabs for Dictation (language and input device picker), Modes (full `ModeConfiguration` editor + bundle ID associations), Account & API (key entry, model picker, usage stats), Context & Privacy (context enable toggle, safety timeout slider, allowed data source toggles, clipboard limit), General (launch at login via `SMAppService`, hotkey display, HUD toggle, reset), and Debugging (enable flag + live log viewer).

## TODO / Gaps
- The status-bar icon itself still does not change with recording/processing state; only the menu item text (Start/Stop Dictation) reflects state.
- Launch-at-login uses `SMAppService.mainApp` only; if a helper target is required, add it and adjust entitlements.

## File Pointers
- App lifecycle and hotkey/HUD wiring: `ContextScribe/App/ContextScribeApp.swift`
- Services: `ContextScribe/Services/*.swift` (audio engine, context, transcription/refinement, injection, permissions, launch at login)
- Models & modes: `ContextScribe/Models/*.swift` (AppConfig, ModeConfiguration/ModeManager, ContextData, DictationProfile, DebugLog)
- UI: `ContextScribe/Views/*.swift` (Settings + Modes editor, FloatingHUD)
- Tests: `ContextScribeTests/*.swift`
