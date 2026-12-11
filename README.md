# ContextScribe

> Intelligent dictation for macOS with AI-powered transcription and context awareness.

[![Platform](https://img.shields.io/badge/platform-macOS%2014.0%2B-blue.svg)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/swift-5.9%2B-orange.svg)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

**Version:** 0.1.0 (Alpha)
**Status:** Active Development

---

## Overview

ContextScribe is a menu bar application that transforms your voice into perfectly formatted text. Hold Fn or ⌃⌘ to talk (or double-tap to latch recording on), speak naturally, release or double-tap again--and watch your words appear with context-aware refinement powered by AI.

### Key Features

- **Inactivity Handling** - Prompt after ~30s silence; auto-stop after ~40s
- **AI Transcription** - OpenAI `gpt-transcribe` (custom vocabulary sent as keywords) or Gemini single-pass audio processing (configurable)
- **Local Transcription** - Optional on-device mode with Cohere Transcribe 2 Nano, a live transcript in the HUD while you speak, and an AI Cleanup toggle in the menu bar
- **Context-Aware Refinement** - AI models (default `gemini-2.5-flash-lite`; `gpt-6-luna` for OpenAI) with clipboard & window awareness
- **Custom Modes** - Built-in profiles for Email, Code, Chat, and Standard, plus a full mode editor for custom modes with bundle ID associations
- **Text Snippets** - Create vocabulary snippets that expand when you say "Insert [name]" or "Paste [name]"
- **Multi-Provider Support** - Works with OpenAI and Gemini APIs, with automatic provider fallback
- **Atomic Paste** - Clipboard backup/restore ensures no data loss
- **Secure** - Keychain API key storage (per provider)
- **Lightweight** - Menu bar only (no dock icon), minimal resource usage

---

## Requirements

### System
- macOS 14.0 (Sonoma) or later
- Intel or Apple Silicon Mac
- Microphone access
- Internet connection (for API calls)

### API
- An API key for at least one supported provider:
  - [OpenAI API key](https://platform.openai.com/api-keys)
  - [Google Gemini API key](https://aistudio.google.com/apikey)

---

## Installation

### Download (Recommended)

1. Go to [Releases](https://github.com/LukasWallrich/ContextScribe/releases/latest)
2. Download the `.zip` file
3. Unzip and drag `ContextScribe.app` to your Applications folder
4. On first launch, macOS will warn about an unidentified developer:
   - **Right-click** (or Control-click) the app and choose **Open**
   - Click **Open** in the dialog
   - You only need to do this once

### Build from Source

```bash
# Clone repository
git clone https://github.com/LukasWallrich/ContextScribe.git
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
- System Settings > Privacy & Security > Microphone > Enable ContextScribe

**Accessibility Access** (Required for paste & context)
- System Settings > Privacy & Security > Accessibility
- Click the lock to unlock
- Click `+` and add ContextScribe.app
- Enable the checkbox

### 2. Configure API Key

1. Click menu bar icon (microphone)
2. Select "Settings..."
3. Go to "Account & API" tab
4. Paste your OpenAI or Gemini API key
5. Click "Update"

Your key is stored securely in macOS Keychain.

### 3. Start Dictating!

- **Hold Fn or Control+Command (⌃⌘)** to start recording, release to stop
- **Or double-tap the hotkey** to toggle recording on/off without holding
- Speak naturally (HUD shows "Listening...")
- **Release the hotkey** or double-tap again (or let it time out after ~40s of silence)
- Watch text appear in focused application

---

## Usage Guide

### Global Hotkeys

**Fn** and **Control+Command (⌃⌘)** by default. ⌃⌘ works on keyboards without an Fn key. Add, edit or remove hotkeys in Settings → General; each is a set of modifier keys (Fn, ⌃, ⌥, ⇧, ⌘) held together.
- Press & hold: Start recording
- Release: Stop recording & process
- Double-tap: Toggle recording on/off
- Triple-tap: Toggle accumulation mode
- Pressing another key while holding a hotkey cancels it, so shortcuts such as ⌃⌘F still work

### Menu Bar

Click the microphone icon to access:
- **Start Dictation** - Manual trigger (or use a hotkey: hold or double-tap)
- **Settings** - Configure all options
- **Quit ContextScribe** - Exit app

### Settings Panels

#### 1. Dictation
- **Language** - Transcription language (EN, ES, FR, DE, JA, ZH, etc.)
- **Microphone Source** - Select input device

#### 2. Modes
- **Built-in Modes** - Standard, Email, Code, Chat
- **Custom Modes** - Create your own with custom prompt rules, icons, and bundle ID associations
- **HUD Override** - Select mode from the floating HUD during recording

#### 3. Account & API
- **API Key** - OpenAI or Gemini key (stored in Keychain, per provider)
- **Refinement Model** - Configurable (default `gemini-2.5-flash-lite`; `gpt-6-luna` for OpenAI)
- **Usage Statistics**
  - Audio Processed: Total recording time
  - Requests: API call count

#### 4. Context & Privacy
- **Enhance with Context** - Toggle context gathering
  - When ON: Analyzes clipboard, window title, app name
  - When OFF: Raw transcript only
- **Safety Timeout** - Max recording duration (1 min to unlimited)
- **Allowed Data Sources** - Choose what context to gather
  - Active App Name
  - Window Title
  - Clipboard Content (adjustable, default 5000 chars)

#### 5. General
- **Launch at Login** - Start automatically on login
- **Global Hotkeys** - Fn and ⌃⌘ by default; add or edit modifier combinations
- **Floating HUD** - Show/hide status overlay
- **Reset Settings** - Restore defaults

---

## Context-Aware Modes

ContextScribe automatically detects your active application and adjusts formatting:

| Mode | Apps | Behavior |
|------|------|----------|
| **Email** | Mail, Outlook, Gmail | Proper capitalization, formal tone |
| **Code** | VS Code, Xcode, IntelliJ | Lowercase, no auto-caps, technical terms |
| **Chat** | Slack, Discord, Messages | Casual, lowercase, emojis OK |
| **Standard** | Everything else | Balanced formatting |

You can also create **custom modes** with your own prompt rules and associate them with specific apps via bundle IDs.

---

## Text Snippets

Create reusable text snippets that expand during dictation:
- Say **"Insert [snippet name]"** or **"Paste [snippet name]"** to expand
- You can also say **"my"** before the name, e.g. "Insert my linkedin"
- Manage snippets in Settings, with suggested common snippets to get started

---

## Troubleshooting

### Microphone Permission Denied
1. System Settings > Privacy & Security > Microphone
2. Find ContextScribe in list
3. Enable checkbox
4. Restart app

### Text Not Pasting
1. Verify Accessibility permission granted (see Setup)
2. Try dictating into TextEdit first
3. Check target app accepts Cmd+V paste

### API Key Errors
- **"API key not found"** - Add key in Settings > Account & API
- **"Invalid API key"** - Verify key is correct and active
- **"Rate limit exceeded"** - Wait a few minutes, check provider usage limits

### Recording Not Starting
1. Check microphone connected and selected
2. Grant microphone permission
3. Ensure no other app is using microphone exclusively
4. Restart ContextScribe

---

## For Developers

### Build Requirements

- macOS 14.0+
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

# Run tests (187 tests across 13 suites)
swift test

# Run with API integration tests
OPENAI_API_KEY=sk-... swift test
```

### Testing

187 comprehensive unit tests across 13 suites. Run with `swift test`.

### API Configuration

- **Transcription Model:** `gpt-transcribe` by default (configurable in Settings)
- **Refinement Model:** `gemini-2.5-flash-lite` by default, or `gpt-6-luna` for OpenAI (configurable in Settings)
- **Audio Format:** WAV (16kHz, mono, PCM)
- **Inactivity Handling:** prompt after ~30s silence; auto-stop after ~40s
- **Safety Timeout:** currently 300s (5 min) via `AppConfig.Audio.safetyTimeoutSeconds` (Settings wiring WIP)

---

## Privacy & Security

### Data Collection
ContextScribe does **NOT** collect or transmit any telemetry, analytics, or usage data to any servers except:
- Audio recordings sent to your configured provider for transcription
- Context + transcript sent to your configured provider for refinement

### Data Storage
- **API Keys** - Stored in macOS Keychain (encrypted, per provider)
- **Settings** - Stored in UserDefaults (local only)
- **Audio Files** - Temporary files deleted immediately after processing
- **No Cloud Sync** - All data stays on your Mac

### Permissions Required
- **Microphone** - Record your voice for transcription
- **Accessibility** - Read window title/clipboard and simulate paste
- **Network** - API calls to your configured provider

---

## Roadmap

### v0.1 (Alpha) - Current Release
- Core dictation workflow
- Context-aware modes (built-in + custom)
- Multi-provider support (OpenAI + Gemini)
- Text snippets
- Launch at login
- Floating HUD
- Comprehensive tests

### v0.2 (Planned)
- [ ] Sound feedback (chimes)
- [ ] Smart punctuation enhancement
- [ ] Custom hotkey configuration
- [ ] Export/import settings

---

## FAQ

**Q: Can I change the hotkey?**
A: Yes, in Settings → General. Fn and ⌃⌘ are the defaults, and you can add any combination of Fn, Control, Option, Shift and Command. Hotkeys are modifier-only, because a global monitor cannot stop a letter key from also reaching the frontmost app.

**Q: Does it work offline?**
A: Yes, with **Local Transcription** (menu bar → "Transcribe Locally (Nano)", or Settings → Account & API). It runs Cohere Transcribe 2 Nano (450M parameters, Apache 2.0) on Apple silicon through [mlx-audio](https://github.com/Blaizzy/mlx-audio); audio never leaves the Mac. With **AI Cleanup** on (default), the transcript text is sent to your refinement model to apply custom vocabulary, context, snippets and mode rules; switch it off in the menu for fully offline use (punctuated, fillers removed, no vocabulary). The HUD shows a live local transcript while you speak, updated twice a second. Needs [uv](https://docs.astral.sh/uv/); the first use downloads about 0.9 GB, and the model stays loaded for 10 minutes after the last dictation (~1–2 GB).

**Q: How much does it cost to use?**
A: Costs depend on the transcription/refinement models you select. See your provider's pricing for the models you use.

**Q: What languages are supported?**
A: Language support depends on the transcription model you select (default `gpt-transcribe`). Select in Settings > Dictation.

---

## Acknowledgments

Built with:
- OpenAI Whisper - Speech recognition
- OpenAI GPT / Google Gemini - Text refinement
- Swift & SwiftUI - macOS development
- SF Symbols - Icons

---

**Last Updated:** 2026-12-08
**Build:** v0.1.0 (1)
