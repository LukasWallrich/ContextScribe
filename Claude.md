# ContextScribe - Reality Check

**Last Updated:** 2025-12-18

## Status
Alpha-quality but end-to-end dictation is present: Fn hold/double-tap → record → transcribe/refine → atomic paste with HUD feedback. Recording has been fragile; avoid risky refactors in the audio path.

## Current Implementation (what the code actually does)
- **App shell:** NSStatusItem menu bar app (`ContextScribeApp.swift`) with static icon, menu items for Start Dictation / Settings / Quit, Fn hold-to-record + double-tap toggle, and a floating HUD near the cursor that shows recording/processing/success/error and allows mode override selection.
- **Dictation pipeline:** `DictationCoordinator` orchestrates recording via `AudioEngineService` (16kHz mono WAV/PCM), polls levels for the HUD waveform, and uses `AudioLevelMonitor` for inactivity handling (prompt after ~30s silence, stop after ~40s; safety timeout currently fixed at 300s).
- **Context & modes:** `ContextManagerService` collects (optionally) clipboard, window title, app name, and bundle ID; clipboard is truncated to the configured max (default 5000). `ModeManager` holds built-in Standard/Email/Code/Chat plus custom modes, used for prompt rules and HUD override.
- **AI calls:** `TranscriptionService` hits `audio/transcriptions` (default `whisper-1`, user-configurable) then `chat/completions` with `AppConfig.systemPrompt`; default refinement model in `AppState` is `gpt-5-nano` (user-configurable). API key is stored/retrieved via `KeychainService`. Refinement falls back to raw text on API errors.
- **Injection & UX:** `InjectionService` performs atomic clipboard backup → Cmd+V paste → restore with a configurable paste delay. HUD auto-hides after success/error. Usage stats (audio seconds, request count) update from the coordinator and persist via `UserDefaults`.
- **Settings UI:** Tabs for Dictation (language and input device picker), Modes (full `ModeConfiguration` editor + bundle ID associations), Account & API (key entry, model picker, usage stats), Context & Privacy (context enable toggle, safety timeout slider, allowed data source toggles, clipboard limit), General (launch at login via `SMAppService`, hotkey display, HUD toggle, reset), and Debugging (enable flag + live log viewer).

## TODO / Gaps
- Safety timeout slider does not affect `AudioLevelMonitor`; recordings still use `AppConfig.Audio.safetyTimeoutSeconds` (300s).
- Menu bar UI is static: icon/status and menu items do not reflect recording/processing state (e.g., no “Stop Dictation” toggle).
- Safety timeout UI claims “No Limit” but current wiring/behavior needs alignment.
- Launch-at-login uses `SMAppService.mainApp` only; if a helper target is required, add it and adjust entitlements.

## File Pointers
- App lifecycle and hotkey/HUD wiring: `ContextScribe/App/ContextScribeApp.swift`
- Services: `ContextScribe/Services/*.swift` (audio engine, context, transcription/refinement, injection, permissions, launch at login)
- Models & modes: `ContextScribe/Models/*.swift` (AppConfig, ModeConfiguration/ModeManager, ContextData, DictationProfile, DebugLog)
- UI: `ContextScribe/Views/*.swift` (Settings + Modes editor, FloatingHUD)
- Tests: `ContextScribeTests/*.swift`
