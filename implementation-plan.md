# ContextScribe Implementation Plan

## Overview

Build a macOS menu bar application for intelligent dictation that captures audio, transcribes via gpt-4o-transcribe, and refines text using gpt-5-nano with context awareness.

**Tech Stack:** Swift/SwiftUI, macOS native, OpenAI API

---

## Phase 1: Project Setup & Infrastructure

### 1.1 Create Xcode Project
- Create new macOS App project with SwiftUI
- Configure as menu bar application (LSUIElement = true)
- Set minimum deployment target: macOS 13.0+
- Add required entitlements:
  - `com.apple.security.device.audio-input` (microphone)
  - `com.apple.security.automation.apple-events` (CGEvent paste)
  - Accessibility permissions (for AXUIElement)

### 1.2 Project Structure
```
ContextScribe/
├── App/
│   └── ContextScribeApp.swift          # Main app entry, menu bar setup
├── Models/
│   ├── AppConfig.swift                  # Configuration constants
│   ├── DictationProfile.swift           # Profile enum & mapping
│   └── ContextData.swift                # Context data model
├── Services/
│   ├── KeychainService.swift            # Secure API key storage
│   ├── AudioCaptureService.swift        # Microphone recording
│   ├── ContextManagerService.swift      # Context gathering
│   ├── TranscriptionService.swift       # OpenAI API calls
│   └── InjectionService.swift           # Atomic paste logic
├── Views/
│   ├── MenuBarView.swift                # Menu bar icon & dropdown
│   ├── FloatingHUDView.swift            # Recording/processing HUD
│   └── SettingsView.swift               # Settings panel
└── Utilities/
    ├── AudioLevelMonitor.swift          # VAD implementation
    └── AccessibilityHelper.swift        # AXUIElement helpers
```

---

## Phase 2: Core Models & Configuration

### 2.1 AppConfig.swift
```swift
struct AppConfig {
    static let safetyTimeoutSeconds: Double = 300.0  // 5 min default
    static let maxContextChars: Int = 2000
    static let silenceThreshold: Float = -45.0       // dB
    static let silenceDuration: Double = 2.0         // seconds
    static let keychainServiceName = "com.contextscribe.apikey"
    static let pasteDelay: UInt32 = 50_000           // 50ms in microseconds
}
```

### 2.2 DictationProfile.swift
- Enum: `standard`, `email`, `code`, `chat`
- Bundle ID mapping dictionary
- Profile detection function

### 2.3 ContextData.swift
- Struct holding: clipboard text, window title, app name, profile, isSecureField flag

---

## Phase 3: KeychainService

### 3.1 Implementation
- `saveAPIKey(_ key: String) throws`
- `loadAPIKey() throws -> String?`
- `deleteAPIKey() throws`
- Use Security framework (SecItemAdd, SecItemCopyMatching, etc.)

---

## Phase 4: Audio Capture Module

### 4.1 AudioCaptureService.swift
- Use AVFoundation for recording
- Configure AVAudioRecorder:
  - Format: m4a (AAC)
  - Sample rate: 16kHz
  - Channels: 1 (mono)
- Start/stop recording methods
- Temporary file storage (cleared on exit)

### 4.2 AudioLevelMonitor.swift
- Monitor audio levels during recording
- Implement VAD logic:
  - Track consecutive silence duration
  - Trigger auto-stop after 2.0s below -45dB
- Safety valve: stop after configurable timeout (default 300s)

### 4.3 Recording Flow
1. User triggers hotkey (hold to record)
2. Start recording + level monitoring
3. Auto-stop on 2s silence OR manual release OR safety timeout
4. Return audio file URL

---

## Phase 5: Context Manager Module

### 5.1 ContextManagerService.swift
**Methods:**
- `gatherContext() -> ContextData`
- `detectProfile(bundleID: String) -> DictationProfile`

### 5.2 Context Gathering (when toggle ON)
1. **Clipboard:** `NSPasteboard.general.string(forType: .string)`
   - Truncate to last 2000 chars if exceeds limit
2. **Window Title:** Use Accessibility API (AXUIElement)
3. **Secure Field Detection:**
   - Check focused element's AXRole/AXSubrole
   - If `AXSecureTextField`: set `isSecureField = true`, abort gathering

### 5.3 Profile Mapping
```swift
let profileMap: [String: DictationProfile] = [
    "com.apple.mail": .email,
    "com.microsoft.Outlook": .email,
    "com.superhuman.Superhuman": .email,
    "com.microsoft.VSCode": .code,
    "com.googlecode.iterm2": .code,
    "com.apple.dt.Xcode": .code,
    "com.tinyspeck.slackmacgap": .chat,
    "com.hnc.Discord": .chat,
    "com.apple.MobileSMS": .chat,
]
```

### 5.4 AccessibilityHelper.swift
- Get frontmost application
- Get focused window title
- Get focused element AXRole/AXSubrole
- Requires Accessibility permission

---

## Phase 6: API Pipeline

### 6.1 TranscriptionService.swift
**Step 1: Transcription (gpt-4o-transcribe)**
- Endpoint: OpenAI Audio Transcription API
- Send m4a file
- Language parameter (configurable, default "en")
- Timeout: ~2x audio duration

**Step 2: Refinement (gpt-5-nano)**
- Endpoint: OpenAI Chat Completion
- Input: raw transcript + context JSON + profile
- Use Master System Prompt from specs
- Timeout: 10 seconds
- Fallback: return raw transcript on failure

### 6.2 API Request Structure
```swift
struct TranscriptionRequest {
    let audioFile: URL
    let language: String
}

struct RefinementRequest {
    let rawTranscript: String
    let context: ContextData
    let profile: DictationProfile
}
```

### 6.3 Master System Prompt
- Include profile name placeholder
- Include context JSON placeholder
- Rules for instruction detection ("Operator" keyword)
- Entity repair from context
- Content safety (no hallucination)
- Profile-specific formatting

---

## Phase 7: Injection Engine

### 7.1 InjectionService.swift
**Atomic Paste Flow:**
1. Check `isSecureField` - abort if true, show notification
2. Backup current clipboard to memory
3. Set clipboard to refined text
4. Simulate Cmd+V via CGEvent
5. Wait 50ms
6. Restore original clipboard

### 7.2 Implementation Details
```swift
func injectText(_ text: String, context: ContextData) throws {
    guard !context.isSecureField else {
        showNotification("Cannot dictate into secure field")
        return
    }

    let originalClipboard = NSPasteboard.general.string(forType: .string)
    defer {
        // Always restore clipboard
        if let original = originalClipboard {
            NSPasteboard.general.setString(original, forType: .string)
        }
    }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)

    simulatePaste()
    usleep(50_000)  // 50ms
}
```

### 7.3 CGEvent Paste Simulation
- Create keydown event for 'V' with Cmd modifier
- Create keyup event
- Post events to HID system

---

## Phase 8: Floating HUD

### 8.1 FloatingHUDView.swift
**Window Properties:**
- Floating level (above all windows)
- Borderless, transparent background
- Pill-shaped design

**Position Logic:**
- Primary: Follow mouse cursor (+20px offset)
- Fallback: Centered at bottom of screen

### 8.2 Visual States
| State | Icon | Text | Extra |
|-------|------|------|-------|
| Recording | Pulsing red dot | "Listening..." | Profile badge |
| Processing | Spinner | "Thinking..." | - |
| Success | Green flash | - | 0.5s then hide |
| Error | Red flash | - | 0.5s then hide |

### 8.3 HUDWindowController
- Show/hide window
- Update state
- Track mouse position (NSEvent.addGlobalMonitorForEvents)

---

## Phase 9: Menu Bar UI

### 9.1 MenuBarView.swift
**Icon States:**
- Idle: microphone icon
- Recording: red pulsing circle
- Processing: hourglass/spinner
- Error: warning icon

### 9.2 Dropdown Menu
- Status indicator
- "Start Dictation" / "Stop Dictation"
- Separator
- "Settings..."
- "Quit"

### 9.3 ContextScribeApp.swift
- Use `MenuBarExtra` (macOS 13+)
- Manage global state via ObservableObject
- Register global hotkey

---

## Phase 10: Settings View

### 10.1 SettingsView.swift
**Sections:**
1. **API Key**
   - SecureField input
   - Save to Keychain button
   - Status indicator

2. **Language**
   - Dropdown with ISO codes
   - Default: "en"

3. **Context**
   - Toggle: "Send App Data"
   - Privacy explanation

4. **Safety**
   - Slider: 1 min to "No Limit"
   - Display current value

5. **Audio**
   - Toggle: "Play sound on start/stop"

---

## Phase 11: Integration & State Management

### 11.1 AppState (ObservableObject)
```swift
class AppState: ObservableObject {
    @Published var isRecording = false
    @Published var isProcessing = false
    @Published var lastError: String?
    @Published var contextEnabled = true
    @Published var safetyTimeout = 300.0
    @Published var language = "en"
    @Published var playSounds = true
}
```

### 11.2 Main Flow Orchestration
1. Hotkey pressed -> Start recording, show HUD
2. Recording stops (VAD/manual/timeout)
3. Show "Processing" state
4. Gather context (if enabled)
5. Call transcription API
6. Call refinement API (with fallback)
7. Inject text via atomic paste
8. Flash success/error, hide HUD

---

## Phase 12: Permissions & Error Handling

### 12.1 Required Permissions
- Microphone access (prompt on first use)
- Accessibility access (System Preferences)
- Automation permission (for paste)

### 12.2 Permission Flow
- Check permissions on launch
- Guide user to System Preferences if denied
- Show clear error messages

### 12.3 Error Handling
- Network errors -> Show notification, return raw transcript
- API errors -> Fallback to raw transcript
- Permission errors -> Guide user to fix
- Secure field -> Block with notification

---

## Implementation Order

1. **Project Setup** - Xcode project, entitlements, structure
2. **Core Models** - AppConfig, profiles, data models
3. **KeychainService** - API key storage
4. **Settings View** - Basic UI for configuration
5. **Menu Bar** - Basic menu bar presence
6. **Audio Capture** - Recording functionality
7. **Audio Level Monitor** - VAD implementation
8. **Context Manager** - Context gathering
9. **Transcription Service** - API integration
10. **Injection Engine** - Atomic paste
11. **Floating HUD** - Visual feedback
12. **Integration** - Wire everything together
13. **Polish** - Error handling, edge cases, sounds

---

## Key Files to Create

| Priority | File | Purpose |
|----------|------|---------|
| 1 | ContextScribeApp.swift | App entry point |
| 1 | AppConfig.swift | Constants |
| 2 | KeychainService.swift | Secure storage |
| 2 | SettingsView.swift | Configuration UI |
| 3 | AudioCaptureService.swift | Recording |
| 3 | AudioLevelMonitor.swift | VAD |
| 4 | ContextManagerService.swift | Context gathering |
| 4 | AccessibilityHelper.swift | AX API wrapper |
| 5 | TranscriptionService.swift | OpenAI API |
| 6 | InjectionService.swift | Atomic paste |
| 7 | FloatingHUDView.swift | HUD UI |
| 7 | MenuBarView.swift | Menu bar UI |
