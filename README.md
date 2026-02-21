# ContextScribe

> Intelligent dictation for macOS with AI-powered transcription and context awareness.

[![Platform](https://img.shields.io/badge/platform-macOS%2013.0%2B-blue.svg)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/swift-5.9%2B-orange.svg)](https://swift.org)
[![License](https://img.shields.io/badge/license-Proprietary-red.svg)]()

**Version:** 0.1.0 (Alpha)
**Status:** Active Development

---

## Overview

ContextScribe is a menu bar application that transforms your voice into perfectly formatted text. Hold Fn to talk (or double-tap Fn to latch recording on), speak naturally, release or double-tap again—and watch your words appear with context-aware refinement powered by AI.

### Key Features

- **Inactivity Handling** - Prompt after ~30s silence; auto-stop after ~40s
- **AI Transcription** - OpenAI `/audio/transcriptions` (default `whisper-1`, configurable)
- **Context-Aware Refinement** - GPT models (default `gpt-5-nano`) with clipboard & window awareness
- **Profile Detection** - Auto-formats for Email, Code, Chat, or Standard contexts
- **Atomic Paste** - Clipboard backup/restore ensures no data loss
- **Secure** - Keychain API key storage
- **Lightweight** - Menu bar only (no dock icon), minimal resource usage

---

## Requirements

### System
- macOS 13.0 (Ventura) or later
- Intel or Apple Silicon Mac
- Microphone access
- Internet connection (for API calls)

### API
- OpenAI API key ([Get one here](https://platform.openai.com/api-keys))

---

## Installation

### Build from Source

```bash
# Clone repository
git clone https://github.com/yourusername/ContextScribe.git
cd ContextScribe

# Build app bundle
./build.sh

# Move to Applications (optional)
mv ContextScribe.app /Applications/

# Launch
open ContextScribe.app
```

---

## Setup

### 1. Grant Permissions

On first launch, macOS will request:

**Microphone Access** (Required)
- Allow when prompted, or:
- System Settings → Privacy & Security → Microphone → Enable ContextScribe

**Accessibility Access** (Required for paste & context)
- System Settings → Privacy & Security → Accessibility
- Click 🔒 to unlock
- Click `+` and add ContextScribe.app
- Enable the checkbox

### 2. Configure API Key

1. Click menu bar icon (microphone)
2. Select "Settings..."
3. Go to "Account & API" tab
4. Paste your OpenAI API key
5. Click "Update"

Your key is stored securely in macOS Keychain.

### 3. Start Dictating!

- **Hold Fn** to start recording, release to stop
- **Or double-tap Fn** to toggle recording on/off without holding
- Speak naturally (HUD shows "Listening...")
- **Release Fn** or double-tap again (or let it time out after ~40s of silence)
- Watch text appear in focused application

---

## Usage Guide

### Global Hotkey

**Fn Key** (default, cannot be changed in v0.1)
- Press & hold: Start recording
- Release: Stop recording & process
- Double-tap: Toggle recording on/off

### Menu Bar

Click the microphone icon to access:
- **Start Dictation** - Manual trigger (or use Fn key: hold or double-tap)
- **Settings** - Configure all options
- **Quit ContextScribe** - Exit app

### Settings Panels

#### 1. Dictation
- **Language** - Transcription language (EN, ES, FR, DE, JA, ZH, etc.)
- **Microphone Source** - Select input device

#### 2. Account & API
- **API Key** - OpenAI key (stored in Keychain)
- **Refinement Model** - gpt-5-nano (fixed in v0.1)
- **Usage Statistics**
  - Audio Processed: Total recording time
  - Requests: API call count

#### 3. Context & Privacy
- **Enhance with Context** - Toggle context gathering
  - When ON: Analyzes clipboard, window title, app name
  - When OFF: Raw transcript only
- **Safety Timeout** - Max recording duration (1 min to unlimited)
- **Allowed Data Sources** - Choose what context to gather
  - Active App Name
  - Window Title
  - Clipboard Content (adjustable, default 5000 chars)

#### 4. General
- **Launch at Login** - Start automatically on login
- **Global Hotkey** - Fn (hold to record, double-tap to toggle)
- **Floating HUD** - Show/hide status overlay
- **Reset Settings** - Restore defaults

---

## Context-Aware Profiles

ContextScribe automatically detects your active application and adjusts formatting:

| Profile | Apps | Behavior |
|---------|------|----------|
| **Email** | Mail, Outlook, Gmail | Proper capitalization, formal tone |
| **Code** | VS Code, Xcode, IntelliJ | Lowercase, no auto-caps, technical terms |
| **Chat** | Slack, Discord, Messages | Casual, lowercase, emojis OK |
| **Standard** | Everything else | Balanced formatting |

Detected from 20+ bundle IDs including:
- Code: com.microsoft.VSCode, com.apple.dt.Xcode, com.jetbrains.*
- Email: com.apple.mail, com.microsoft.Outlook
- Chat: com.tinyspeck.slackmacgap, com.hnc.Discord

---

## Troubleshooting

### Microphone Permission Denied
1. System Settings → Privacy & Security → Microphone
2. Find ContextScribe in list
3. Enable checkbox
4. Restart app

### Text Not Pasting
1. Verify Accessibility permission granted (see Setup)
2. Try dictating into TextEdit first
3. Check target app accepts Cmd+V paste

### API Key Errors
- **"API key not found"** - Add key in Settings → Account & API
- **"Invalid API key"** - Verify key is correct and active
- **"Rate limit exceeded"** - Wait a few minutes, check OpenAI usage limits

### Recording Not Starting
1. Check microphone connected and selected
2. Grant microphone permission
3. Ensure no other app is using microphone exclusively
4. Restart ContextScribe

---

## For Developers

### Build Requirements

- macOS 13.0+
- Xcode 15+ or Swift 6.2.1+
- Swift Package Manager (no external dependencies)

### Build Commands

```bash
# Debug build (executable only)
swift build

# Release build (executable only)
swift build -c release

# Full app bundle
./build.sh

# Run tests (99 tests, 2 require API key)
swift test

# Run with API integration tests
OPENAI_API_KEY=sk-... swift test
```

### Testing

99 comprehensive unit tests across 8 suites. Run with `swift test`.

### API Configuration

- **Transcription Model:** `whisper-1` by default (configurable in Settings)
- **Refinement Model:** `gpt-5-nano` by default (configurable in Settings)
- **Audio Format:** WAV (16kHz, mono, PCM)
- **Inactivity Handling:** prompt after ~30s silence; auto-stop after ~40s
- **Safety Timeout:** currently 300s (5 min) via `AppConfig.Audio.safetyTimeoutSeconds` (Settings wiring WIP)

---

## Privacy & Security

### Data Collection
ContextScribe does **NOT** collect or transmit any telemetry, analytics, or usage data to any servers except:
- Audio recordings sent to OpenAI `/audio/transcriptions` for transcription (model configurable; default `whisper-1`)
- Context + transcript sent to OpenAI `chat/completions` for refinement (model configurable; default `gpt-5-nano`)

### Data Storage
- **API Keys** - Stored in macOS Keychain (encrypted)
- **Settings** - Stored in UserDefaults (local only)
- **Audio Files** - Temporary files deleted immediately after processing
- **No Cloud Sync** - All data stays on your Mac

### Permissions Required
- **Microphone** - Record your voice for transcription
- **Accessibility** - Read window title/clipboard and simulate paste
- **Network** - API calls to OpenAI (api.openai.com)

---

## Roadmap

### v0.1 (Alpha) - Current Release
- ✅ Core dictation workflow
- ✅ Context-aware profiles
- ✅ Launch at login
- ✅ Floating HUD
- ✅ Comprehensive tests

### v0.2 (Planned)
- [ ] Sound feedback (chimes)
- [ ] Smart punctuation enhancement
- [ ] Custom hotkey configuration
- [ ] Export/import settings

---

## FAQ

**Q: Why Fn key? Can I change it?**
A: Fn is ergonomic (thumb press) and rarely used for dictation-length holds. Custom hotkeys coming in v0.2, and you can now double-tap Fn to latch recording without holding.

**Q: Does it work offline?**
A: No, v0.1 requires internet for OpenAI API. Offline mode planned for v0.3.

**Q: How much does it cost to use?**
A: Costs depend on the transcription/refinement models you select. See OpenAI pricing for the models you use.

**Q: What languages are supported?**
A: Language support depends on the transcription model you select (default `whisper-1`). Select in Settings → Dictation.

---

## License

ContextScribe v0.1 - Proprietary Software
© 2025. All rights reserved.

---

## Acknowledgments

Built with:
- OpenAI `whisper-1` - Speech recognition
- OpenAI GPT-5-nano - Text refinement
- Swift & SwiftUI - macOS development
- SF Symbols - Icons

---

**Last Updated:** 2025-12-18
**Build:** v0.1.0 (1)
