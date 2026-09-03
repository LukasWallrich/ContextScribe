# ContextScribe - Reality Check

**Last Updated:** 2026-08-22

## Status
Alpha-quality but end-to-end dictation is present: Fn hold/double-tap → record → transcribe/refine → atomic paste with HUD feedback. Transcription is fully local; refinement defaults to a cloud model (text only — audio never leaves the machine) with on-device fallback. Recording has been fragile; avoid risky refactors in the audio path.

## Current Implementation (what the code actually does)
- **App shell:** NSStatusItem menu bar app (`ContextScribeApp.swift`) with a still-static status icon, a Start/Stop Dictation menu item that tracks recording state, plus Settings / Quit, Fn hold-to-record + double-tap toggle, and a floating HUD near the cursor that shows recording/processing/success/error and allows mode override selection.
- **Dictation pipeline:** `DictationCoordinator` orchestrates recording via `AudioEngineService` (16kHz mono WAV/PCM), polls levels for the HUD waveform, and uses `AudioLevelMonitor` for inactivity handling (prompt after ~30s silence, stop after ~40s). The safety-timeout slider is wired: the coordinator pushes its value into `AudioLevelMonitor.setSafetyTimeout`, and 0 disables the timeout ("No Limit").
- **Local transcription:** `LocalTranscriptionService` wraps the macOS 26 Speech framework (`SpeechAnalyzer` + `DictationTranscriber`). A live session starts when recording starts; `AudioEngineService.onConvertedBuffer` forwards every converted buffer into it, so volatile results stream to the HUD as live preview. On stop, `finalizeSession()` returns the full transcript. Retries of failed recordings re-transcribe the saved WAV via `transcribeFile`. A missing dictation model is downloaded automatically (at launch, on language change, and after a failed attempt), with progress notifications; Settings → Local Models remains the manual fallback. Requires speech-recognition permission (`NSSpeechRecognitionUsageDescription`) and an installed dictation model for the selected language.
- **Refinement:** the engine is user-selectable (`refinementEngine`: "gemini" default / "openai" / "local"). `CloudRefinementService` calls the provider's OpenAI-compatible chat-completions endpoint (defaults: `gemini-3.1-flash-lite`; `gpt-4.1-nano` on OpenAI's priority tier) with keys from `KeychainService`; any cloud failure falls back to `LocalRefinementService` (Apple Intelligence via FoundationModels), and its failure to raw text. Both paths share `AppConfig.localRefinementInstructions` (compact, few-shot) and guardrails that discard ballooning or low-word-overlap outputs (refusals/inventions) in favour of the raw transcript.
- **Accumulation mode:** Triple-tap Fn (or the menu toggle) enables accumulation via `AccumulationManager`; while active, refined dictations collect in a buffer instead of pasting immediately, and the buffer can be released to the clipboard as a single block.
- **Context & modes:** `ContextManagerService` collects (optionally) clipboard, window title, app name, and bundle ID; clipboard is truncated to the configured max (default 5000). `ModeManager` holds built-in Standard/Email/Code/Chat plus custom modes, used for prompt rules and HUD override.
- **Injection & UX:** `InjectionService` performs atomic clipboard backup → Cmd+V paste → restore with a configurable paste delay. HUD auto-hides after success/error. Usage stats (audio seconds, request count) update from the coordinator and persist via `UserDefaults`.
- **Settings UI:** Tabs for Dictation (language and input device picker), Modes (full `ModeConfiguration` editor + bundle ID associations), Local Models (refinement-engine picker + per-provider API keys, Apple Intelligence status, speech permission, dictation-model download), Context & Privacy (context enable toggle, safety timeout slider, allowed data source toggles, clipboard limit), General (launch at login via `SMAppService`, hotkey display, HUD toggle, reset), and Debugging (enable flag + live log viewer).
- **Platform:** Deployment target macOS 26 (SPM tools 6.2); requires Apple Silicon with Apple Intelligence for refinement — transcription alone works wherever macOS 26 runs.

## TODO / Gaps
- The status-bar icon itself still does not change with recording/processing state; only the menu item text (Start/Stop Dictation) reflects state.
- Launch-at-login uses `SMAppService.mainApp` only; if a helper target is required, add it and adjust entitlements.

## File Pointers
- App lifecycle and hotkey/HUD wiring: `ContextScribe/App/ContextScribeApp.swift`
- Services: `ContextScribe/Services/*.swift` (audio engine, context, local speech transcription (`LocalTranscriptionService`), local refinement (`LocalRefinementService`), injection, permissions, launch at login)
- Models & modes: `ContextScribe/Models/*.swift` (AppConfig incl. compact local refinement instructions, ModeConfiguration/ModeManager, ContextData, DictationProfile, DebugLog)
- UI: `ContextScribe/Views/*.swift` (Settings + Modes editor, FloatingHUD)
- Tests: `ContextScribeTests/*.swift`
- Build/test: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build` (plain CLT toolchain fails on SwiftUI #Preview macros)
