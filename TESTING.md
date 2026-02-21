# ContextScribe v0.1 - Manual Testing Checklist

Complete this checklist before each alpha release.

## Pre-Flight

- [ ] macOS version: 13.0+ confirmed
- [ ] OpenAI API key available
- [ ] Build completes without warnings: `./build.sh`
- [ ] All tests pass: `swift test` (99 tests)

---

## 1. Installation & First Launch

- [ ] ContextScribe.app in `/Applications/` or project root
- [ ] Double-click to launch
- [ ] App appears in menu bar (microphone icon visible)
- [ ] No dock icon (LSUIElement working)
- [ ] Microphone permission dialog appears
- [ ] Grant microphone → permission granted successfully

---

## 2. Permissions Setup

### Microphone
- [ ] System Settings → Privacy → Microphone shows ContextScribe
- [ ] Checkbox enabled
- [ ] Deny permission → app shows error
- [ ] Re-grant permission → app works

### Accessibility
- [ ] Dictate without accessibility → prompt or error
- [ ] System Settings → Privacy → Accessibility
- [ ] Add ContextScribe → enabled
- [ ] Dictate → text pastes successfully

---

## 3. Settings Window

### Access
- [ ] Menu bar → "Settings..." opens window
- [ ] Window shows 4 tabs: Dictation, Account & API, Context & Privacy, General

### Dictation Tab
- [ ] Language dropdown shows options
- [ ] Microphone source dropdown shows devices
- [ ] Changing language persists after restart

### Account & API Tab
- [ ] API key field present (secure field)
- [ ] Paste API key → Click "Update" → no error
- [ ] Refinement model shows "gpt-5-nano"
- [ ] Usage cards show: Audio Processed + Requests

### Context & Privacy Tab
- [ ] "Enhance with Context" toggle works
- [ ] Safety Timeout slider (1 min to No Limit)
- [ ] Data sources checkboxes (all default ON)

### General Tab
- [ ] "Launch at Login" toggle present
- [ ] Global Hotkey shows "Fn"
- [ ] "Floating HUD" toggle works
- [ ] "Reset Application Settings..." button present

---

## 4. Dictation Workflow

### Basic Recording
- [ ] Click menu bar → "Start Dictation"
- [ ] HUD shows "Listening..." + profile name
- [ ] Speak: "Hello world" clearly
- [ ] Stop dictation (release Fn or double-tap Fn) → HUD shows "Thinking..."
- [ ] Text appears in focused app
- [ ] HUD shows "Done" → auto-hides

### Fn Key Trigger
- [ ] Open TextEdit, place cursor
- [ ] Press and hold Fn key → HUD shows "Listening..."
- [ ] Speak: "This is a test"
- [ ] Release Fn key → text appears

### Inactivity Timeout (Silence)
- [ ] Press Fn, speak: "One"
- [ ] Stop speaking for ~40 seconds
- [ ] HUD auto-stops → "Thinking..."
- [ ] Text appears without releasing Fn

### Safety Timeout
- [ ] Note: The Settings safety timeout slider is currently not wired into the recording stop logic.
- [ ] Current behavior uses `AppConfig.Audio.safetyTimeoutSeconds` (300s) via `AudioLevelMonitor`.

---

## 5. Context-Aware Profiles

### Email Profile
- [ ] Open Apple Mail
- [ ] Dictate: "please send me the report"
- [ ] Expected: "Please send me the report." (capitalized)
- [ ] HUD shows "Email" profile

### Code Profile
- [ ] Open VS Code or Xcode
- [ ] Dictate: "function get user name"
- [ ] Expected: "function get user name" (lowercase)
- [ ] HUD shows "Code" profile

### Chat Profile
- [ ] Open Slack or Messages
- [ ] Dictate: "hey how's it going"
- [ ] Expected: "hey how's it going" (casual)
- [ ] HUD shows "Chat" profile

### Standard Profile
- [ ] Open TextEdit
- [ ] Dictate: "the quick brown fox"
- [ ] Expected: "The quick brown fox." (balanced)
- [ ] HUD shows "Standard" profile

---

## 6. Context Enhancement

### With Context ON
- [ ] Settings → Context: ON
- [ ] Copy "Anthropic" to clipboard
- [ ] Dictate: "I work at anthropic" (pronounce unclearly)
- [ ] Expected: "I work at Anthropic" (uses clipboard spelling)

### With Context OFF
- [ ] Settings → Context: OFF
- [ ] Copy "Anthropic" to clipboard
- [ ] Dictate: "I work at anthropic"
- [ ] Expected: Raw transcript

### Clipboard Backup/Restore
- [ ] Copy "ORIGINAL TEXT" to clipboard
- [ ] Dictate: "new text"
- [ ] After paste → clipboard still contains "ORIGINAL TEXT"

---

## 7. API Integration

### Valid API Key
- [ ] Settings → paste valid key → Update
- [ ] Dictate: "test one two three"
- [ ] Text appears refined
- [ ] Usage stats increment

### Invalid API Key
- [ ] Settings → paste "invalid-key" → Update
- [ ] Dictate: "test"
- [ ] Error shown (in HUD or settings)

### No API Key
- [ ] Fresh install (no Keychain entry)
- [ ] Dictate: "test"
- [ ] Error: "API key not found"
- [ ] Add key → dictate works

---

## 8. Floating HUD States

### HUD Enabled
- [ ] Settings → General → Floating HUD: ON
- [ ] Dictate → HUD appears near cursor
- [ ] HUD shows all states:
  - [ ] Recording (red waveform, "Listening...", profile subtitle)
  - [ ] Processing (blue hourglass, "Thinking...")
  - [ ] Success (green checkmark, "Done")
  - [ ] Error (red exclamation, error message)
- [ ] HUD auto-hides after 0.5s (success) or 2s (error)

### HUD Disabled
- [ ] Settings → General → Floating HUD: OFF
- [ ] Dictate → no HUD appears
- [ ] Text still pastes correctly

---

## 9. Launch at Login

### Enable
- [ ] Settings → General → Launch at Login: ON
- [ ] System Settings → General → Login Items
- [ ] ContextScribe listed
- [ ] Logout and login
- [ ] App auto-starts in menu bar

### Disable
- [ ] Settings → General → Launch at Login: OFF
- [ ] Logout and login
- [ ] App does NOT auto-start

### Persistence
- [ ] Enable launch at login
- [ ] Quit app manually
- [ ] Relaunch app
- [ ] Setting still ON

---

## 10. Settings Persistence

- [ ] Change language to Spanish
- [ ] Change safety timeout to 60s
- [ ] Toggle context OFF
- [ ] Quit app (Cmd+Q)
- [ ] Relaunch app
- [ ] All settings retained:
  - [ ] Language: Spanish
  - [ ] Safety timeout: 60s
  - [ ] Context: OFF

---

## 11. Error Handling

### Microphone Denied
- [ ] System Settings → Microphone → Disable ContextScribe
- [ ] Dictate → error message shown
- [ ] Re-enable → dictate works

### Accessibility Denied
- [ ] System Settings → Accessibility → Remove ContextScribe
- [ ] Dictate → records but paste fails
- [ ] Re-add → dictate and paste works

### No Network
- [ ] Disable Wi-Fi
- [ ] Dictate: "test"
- [ ] Error: Network/API error
- [ ] Re-enable Wi-Fi → works

---

## 12. Performance & Stability

### Long Recording
- [ ] Settings → Safety Timeout: No Limit
- [ ] Dictate for 60+ seconds continuously
- [ ] No crashes
- [ ] Memory usage stable (Activity Monitor)

### Rapid Recordings
- [ ] Dictate 10 times in quick succession (1-2s each)
- [ ] No crashes
- [ ] All recordings transcribed

### Multi-App
- [ ] Dictate into TextEdit → works
- [ ] Switch to Mail → dictate → works
- [ ] Switch to Slack → dictate → works
- [ ] Profile detection correct each time

---

## 13. Edge Cases

### Empty Recording
- [ ] Press Fn → immediately release (< 0.5s)
- [ ] Behavior: Should ignore or show error

### No Speech
- [ ] Press Fn → wait in silence for 5s
- [ ] VAD detects silence → stops
- [ ] No text pasted (or empty)

### Background Noise
- [ ] Play music/TV in background
- [ ] Dictate clearly: "the quick brown fox"
- [ ] Text appears (may have noise artifacts)

### Multiple Languages
- [ ] Settings → Language: Spanish
- [ ] Dictate in Spanish: "hola mundo"
- [ ] Expected: "Hola mundo"
- [ ] Settings → Language: English
- [ ] Dictate: "hello world"
- [ ] Expected: "Hello world"

---

## 14. Menu Bar Behavior

- [ ] Menu bar icon visible at all times
- [ ] Click icon → menu appears instantly
- [ ] Menu items:
  - [ ] "ContextScribe" (disabled)
  - [ ] "Start Dictation (Hold Fn)"
  - [ ] "Settings..." (Cmd+,)
  - [ ] "Quit ContextScribe" (Cmd+Q)

---

## 15. Quit & Cleanup

- [ ] Quit via menu → "Quit ContextScribe"
- [ ] App quits cleanly (no crash logs)
- [ ] Menu bar icon disappears
- [ ] No background processes remain (Activity Monitor)
- [ ] Relaunch → all settings intact

---

## 16. App Icon

- [ ] Finder → Applications → ContextScribe.app
- [ ] Custom icon visible (not generic)
- [ ] Icon displays correctly at all sizes

---

## Test Summary

**Date:** _____________
**Tester:** _____________
**Build:** v0.1.0 (1)
**macOS:** _____________

**Results:**
- Total Tests: _____ / _____
- Pass: _____
- Fail: _____
- Blocked: _____

**Critical Issues:**
_________________________________________

**Minor Issues:**
_________________________________________

**Notes:**
_________________________________________

---

## Sign-Off

- [ ] All critical tests pass
- [ ] No crashes or data loss
- [ ] Ready for alpha distribution

**Approved by:** _____________
**Date:** _____________
