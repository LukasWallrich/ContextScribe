# ContextScribe - Reality Check

**Last Updated:** 2025-12-09

## Status
Alpha-quality but end-to-end dictation is present: Fn hold/double-tap → record (VAD) → transcribe/refine → atomic paste with HUD feedback. Several settings are informational only and key safety/permission flows still need wiring.

## Current Implementation (what the code actually does)
- **App shell:** NSStatusItem menu bar app (`ContextScribeApp.swift`) with static icon, menu items for Start Dictation / Settings / Quit, Fn hold-to-record + double-tap toggle, and a floating HUD near the cursor that shows recording/processing/success/error and allows mode override selection.
- **Dictation pipeline:** `DictationCoordinator` orchestrates recording (`AudioCaptureService`, 16kHz mono m4a), VAD via `AudioLevelMonitor` (-45dB for 2s, fixed 300s safety timeout), context gather, OpenAI calls, and injection.
- **Context & modes:** `ContextManagerService` collects clipboard, window title, app name, and bundle ID; clipboard is truncated to the configured max (default 5000). `ModeManager` holds built-in Standard/Email/Code/Chat plus custom modes, used for prompt rules and HUD override.
- **AI calls:** `TranscriptionService` hits `audio/transcriptions` (gpt-4o-transcribe) then `chat/completions` with `AppConfig.systemPrompt`; default refinement model in AppState is `gpt-4o-mini` (user-selectable). API key is stored/retrieved via `KeychainService`. Refinement falls back to raw text on API errors.
- **Injection & UX:** `InjectionService` performs atomic clipboard backup → Cmd+V paste → restore with a configurable paste delay. HUD auto-hides after success/error. Usage stats (audio seconds, request count) update from the coordinator and persist via `UserDefaults`.
- **Settings UI:** Tabs for Dictation (language and input device picker), Modes (full `ModeConfiguration` editor + bundle ID associations), Account & API (key entry, model picker, usage stats), Context & Privacy (context enable toggle, safety timeout slider, allowed data source toggles, clipboard limit), General (launch at login via `SMAppService`, hotkey display, HUD toggle, reset), and Debugging (enable flag + live log viewer).

## TODO / Gaps
- Safety timeout slider does not affect `AudioLevelMonitor`; recordings always use the 300s constant from `AppConfig`. Wire `appState.safetyTimeout` into the monitor.
- Allowed data source toggles (app/window/clipboard) are local state only and not persisted or enforced; context gathering always includes everything when enabled.
- Menu bar UI is static: icon/status and menu items do not reflect recording/processing state (e.g., no “Stop Dictation” toggle).
- Permission UX is incomplete: microphone permission is checked, but accessibility/automation are not surfaced or requested before injection/context reads.
- Safety timeout UI claims “No Limit” but the slider range is 60–600s only; align copy and behavior.
- Tests are light (8 small suites; integration tests skipped) and at least one assertion (`AppConfigTests` expecting “Profile Formatting”) does not match the current prompt string—coverage/accuracy needs improvement.
- Launch-at-login uses `SMAppService.mainApp` only; if a helper target is required, add it and adjust entitlements.

## File Pointers
- App lifecycle and hotkey/HUD wiring: `ContextScribe/App/ContextScribeApp.swift`
- Services: `ContextScribe/Services/*.swift` (audio capture, context, transcription/refinement, injection, launch at login)
- Models & modes: `ContextScribe/Models/*.swift` (AppConfig, ModeConfiguration/ModeManager, ContextData, DictationProfile, DebugLog)
- UI: `ContextScribe/Views/*.swift` (Settings + Modes editor, FloatingHUD)
- Tests: `ContextScribeTests/*.swift`
