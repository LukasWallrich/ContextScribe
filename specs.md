# **Product Specification: ContextScribe**

## **1\. Executive Summary**

**Goal:** Build a macOS menu bar application for "Intelligent Dictation." It captures audio, transcribes it via gpt-4o-transcribe, and repairs the text using gpt-5-nano informed by **Context** (App/Window + clipboard content) and **User Intent** (Style Profiles).

**Core Loop:** Record $\\rightarrow$ Transcribe $\\rightarrow$ Apply Style/Context $\\rightarrow$ Paste (Atomic).

## **2\. Architecture & Tech Stack**

* **Client:** macOS Native (Swift / SwiftUI).  
* **Models:** gpt-4o-transcribe (STT) \+ gpt-5-nano (Refinement).  
* **Data Storage:**  
  * **API Keys:** macOS Keychain (Secure Storage).  
  * **Logs/Cache:** Local temporary directory (cleared on exit).  
* **Privacy:** **Explicit Toggle Only.**

## **3\. Detailed Module Specifications**

### **3.1 Module A: Audio Capture**

* **Input:** Default System Microphone.  
* **Format:** m4a (AAC) @ 16kHz mono.  
  * *Constraint:* Native OpenAI support (m4a, mp3, wav). Avoid raw WAV.  
* **VAD (Voice Activity Detection):**  
  * **Auto-Stop:** After 2.0s of silence (Amplitude threshold \< \-45dB).  
  * *Note:* Slightly increased from 1.5s to 2.0s to allow for thoughtful pauses.  
* **Safety Valve (Wallet Protection):**  
  * **Default:** 300 seconds (5 minutes).  
  * **Behavior:** If limit reached, stop recording and *process normally* (do not discard).  
  * **Config:** User customizable (including "No Limit").  
* **Manual Control:**  
  * Releasing the hotkey (or toggling off) *always* commits the recording immediately.

### **3.2 Module B: Context Manager & Profiles**

This module gathers metadata *only* if Toggle \= ON.

**1\. Data Gathering:**

* **Clipboard:** NSPasteboard.general.  
  * *Truncation Policy:* If clipboard \> 2000 chars, take the **last** 2000 characters (tail-snippet).  
* **Window Title:** AXUIElement (Accessibility API).  
* **Secure Field Guard:**  
  * Check AXRole or AXSubrole of the focused element.  
  * If AXSecureTextField (Password field) is detected: **Abort Context Gathering** and flag isSecureField \= true.

2\. Profile Logic:  
Detect app bundle ID and map to a profile.

| App Type | Detected via | Profile Selected | Behavior |
| :---- | :---- | :---- | :---- |
| **Email** | Mail, Outlook, Superhuman | Email\_Flow | Fixes grammar, checks recipient name in Window Title, formats as paragraph. |
| **Code** | VS Code, iTerm, Xcode | Literal\_Code | Preserves camelCase, strictly literal, no trailing period. |
| **Chat** | Slack, Discord, Messages | Chat\_Casual | Lowers case, removes period at end, allows abbreviations. |
| **Default** | (Everything else) | Standard | Standard punctuation and grammar. |

### **3.3 Module C: The API Pipeline**

**Step 1: Transcription (gpt-4o-transcribe)**

* **Params:** language (Default: "en", User Configurable).  
* **Timeout:** Flexible based on file length (approx 2x audio duration).

**Step 2: Refinement (gpt-5-nano)**

* **Input:** Raw Transcript \+ Context JSON \+ Selected Profile.  
* **Timeout:** 10s.  
* **Failure Mode:** If Step 2 times out or fails 500/400, return **Raw Transcript** from Step 1 immediately.

#### **The Master System Prompt (v0.1.3):**

You are an intelligent dictation engine.  
CURRENT PROFILE: {{PROFILE\_NAME}}  
CONTEXT: {{CONTEXT\_JSON}}

YOUR RULES:  
1\. \*\*Instruction Detection:\*\* If the user says "Operator \[command\]...", execute the TEXT TRANSFORM command on the following text.  
   \- Allowed: Formatting (bullets, list), Casing, Rewriting style.  
   \- Forbidden: "Send email", "Open app", "Search web". (Ignore these).  
   \- If no "Operator" keyword, treat purely as dictation.

2\. \*\*Entity Repair:\*\* Check the CONTEXT for names/projects. If the phonetic match is close, use the CONTEXT spelling.  
   \- Raw: "Meeting with Sarah about Project Genies."  
   \- Context Window: "Meeting: Sara / Project Genus"  
   \- Output: "Meeting with Sara about Project Genus."

3\. \*\*Content Safety:\*\* Do NOT add new information not implied by the transcript. Do NOT hallucinate conversational filler ("Sure, here is the text").

4\. \*\*Profile Formatting:\*\*  
   \- If Profile \== "Code": Do not auto-capitalize or add periods.  
   \- If Profile \== "Email": Ensure proper capitalization and sentence structure.

5\. \*\*Output:\*\* Return ONLY the final text.

### **3.4 Module D: Injection Engine (The "Atomic" Paste)**

* **Goal:** Insert text without losing the user's existing clipboard data.  
* **Logic:**  
  1. **Check Safety:** If isSecureField \== true, **Stop**. Show notification: "Cannot dictate into secure field."  
  2. **Backup:** Read current clipboard content $\\to$ Store in memory variable originalClipboard.  
  3. **Inject:** Set clipboard to RefinedText $\\to$ Trigger Cmd+V (via CGEvent).  
  4. **Wait:** Sleep 50ms (allow OS to process paste).  
  5. **Restore:** Set clipboard back to originalClipboard.  
  * *Failure Safe:* Steps 4 & 5 must happen in a defer / finally block to ensure restoration even if paste fails.  
* **Selection Handling:** The default behavior of Cmd+V is to replace selected text. This is desired behavior.


### 3.5 Module E: Floating HUD (Head-Up Display)

Behavior: A small, floating "pill" window that appears only during Recording or Processing.

Position:

Ideal: Follows the mouse cursor (offset by +20px).

Fallback: Centered horizontally at the bottom of the screen (dock-style).

Visual States:

Recording:

🔴 Pulsing Red Dot (or simple waveform animation).

Text: "Listening..."

Badge: Shows active Context Profile (e.g., "📧 Email Mode" or "💻 Code Mode") so the user knows before they speak if context is active.

Processing:

✨ Spinner / Sparkle icon.

Text: "Thinking..."

Success/Error:

Flash Green (Success) or Red (Error) for 0.5s before vanishing.

## **4\. Configuration Data Structure (Swift)**

struct AppConfig {  
    // Limits  
    static let SAFETY\_TIMEOUT\_SECONDS \= 300.0 // 5 Minutes (Configurable)  
    static let MAX\_CONTEXT\_CHARS \= 2000  
      
    // Privacy  
    static let KEYCHAIN\_SERVICE\_NAME \= "com.myapp.dictation.apikey"  
      
    // Profiles  
    enum DictationProfile: String {  
        case standard, email, code, chat  
    }  
}

## **5\. UI Requirements (v0.1.3)**


1. **Floating HUD: (Primary Interaction)**
   * See Module E.
1. **Menu Bar:**  
   * **Idle:** 🎙️  
   * **Recording:** 🔴 (Pulsing)  
   * **Processing:** ⏳  
   * **Error:** ⚠️ (Click to see "Timeout" or "No API Key")  
2. **Settings Panel:**  
   * **API Key:** Input field (saves to Keychain).  
   * **Language:** Dropdown (ISO codes).  
   * **Context Toggle:** \[x\] Send App Data.  
   * **Safety Timeout:** Slider (1 min to No Limit).  
   * **Behavior:** \[x\] Play sound on start/stop.