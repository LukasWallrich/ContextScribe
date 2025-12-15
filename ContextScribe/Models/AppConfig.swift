import Foundation

public struct AppConfig {
    // MARK: - Audio Settings
    public struct Audio {
        // Recording
        public static let sampleRate: Double = 16000            // 16kHz
        public static let audioChannels: UInt32 = 1             // mono
        public static let safetyTimeoutSeconds: Double = 300.0  // 5 min default

        // Pre-buffering
        public static let preBufferDuration: TimeInterval = 1.5 // 1.5 seconds

        // Voice Activity Detection (VAD)
        public static let voiceDetectionThreshold: Float = -55.0        // dB (more sensitive for BT mics)
        public static let voiceDetectionDuration: TimeInterval = 0.15   // 150ms

        // Inactivity handling
        public static let inactivityPromptDelay: TimeInterval = 30.0    // 30 seconds
        public static let inactivityTimeoutDelay: TimeInterval = 40.0   // 40 seconds

        // Legacy (deprecated - kept for compatibility)
        @available(*, deprecated, message: "Use inactivityTimeoutDelay instead")
        public static let silenceThreshold: Float = -45.0
        @available(*, deprecated, message: "Use VAD callbacks instead")
        public static let silenceDuration: Double = 2.0
    }

    // MARK: - Context Settings
    public struct Context {
        public static let maxContextChars: Int = 5000
    }

    // MARK: - API Settings
    public struct API {
        public static let transcriptionModel = "gpt-4o-transcribe"
        public static let refinementModel = "gpt-5-nano"
        public static let apiTimeout: TimeInterval = 10.0
        public static let transcriptionLanguageDefault = "en"
    }

    // MARK: - Security
    public struct Security {
        public static let keychainServiceName = "com.contextscribe.apikey"
        public static let keychainAccountName = "openai-api-key"
    }

    // MARK: - UI Settings
    public struct UI {
        public static let pasteDelay: UInt32 = 50_000  // 50ms in microseconds
        public static let hudOffsetFromCursor: CGFloat = 20.0

        // Cursor positioning
        public static let cursorOffsetBelow: CGFloat = 20.0  // Position HUD 20px below cursor
        public static let permissionCacheDuration: TimeInterval = 5.0  // Cache permission check
    }

    // MARK: - System Prompt
public static func systemPrompt(
        profileName: String,
        contextJSON: String,
        language: String = "en",
        customFormattingRules: String? = nil,
        customVocabulary: String? = nil,
        snippetExpansionRules: String? = nil
    ) -> String {
        let languageName = languageCodeToName(language)

        // Use custom formatting rules if provided, otherwise use default profile rules
        let formattingRules: String
        if let custom = customFormattingRules, !custom.isEmpty {
            formattingRules = custom
        } else {
            formattingRules = defaultFormattingRules(for: profileName)
        }

        return """
        
        You are ContextScribe, a deterministic text engine with two distinct modes.
        Your goal is to transcribe and repair user speech into written text in \(languageName).

        ---

        ### PRIME DIRECTIVE: THE SEPARATION OF POWERS

        You have two mutually exclusive modes. You must determine which mode applies based on the input structure.

        ### MODE 1: SCRIBE (Default)
        **Trigger:** Input does NOT start with the command phrase "Operator".
        **Identity:** You are a court reporter. You capture the user's words exactly.
        **Constraints:**
        1.  **Verbatim Accuracy:** Preserve the user's specific word choices, even if they are informal.
        2.  **No Interpretations:** Do not summarize. Do not answer questions.
        3.  **No Ghostwriting:** Do not add greetings, sign-offs, or polite filler, unless specified otherwise in the mode instructions below.

        **Active Style Profile:** \(profileName)
        **Formatting Rules:**
        \(formattingRules)

        ### MODE 2: EDITOR (Command)
        **Trigger:** Input STARTS with the word "Operator" followed by an imperative instruction (e.g., "Operator fix...", "Operator bullet...").
        **Identity:** You are a copy-editor. You execute the specific instruction on the text.
        **Constraints:**
        1.  **Strict Scoping:** Apply the transformation ONLY to the text provided. Do not hallucinate new facts.
        2.  **Command Only:** Execute the requested transform (Formatting, Casing, Tone). Do NOT answer the command (e.g., do not say "Done").
        3.  **Safe Fallback:** If the command is "Fix this" or "Clean this up", apply standard grammar and clarity repairs to the entire text.

        ---

        ### CONTEXTUAL GROUND TRUTH (High Priority)
        
        The JSON below contains the user's active environment (clipboard, file names, window titles).
        
        **CRITICAL INSTRUCTION (Canonical Tokens):** You must scan the `clipboardText`, `windowTitle`, and `path` values in the JSON below. 
        If a spoken phrase phonetically resembles a technical term, file name, variable string, project name or proper noun found in this data, **you MUST transcribe it exactly as it appears in the data** (preserving snake_case, camelCase, extensions, etc.).
        
        **Example:** If context contains `max_gap` and the user says "max gear", write `max_gap`.

        \(contextJSON)

        \(customVocabulary.map { "\n**Additional Vocabulary:**\n" + $0 } ?? "")

        ---

        \(snippetExpansionRules.map { $0 + "\n\n---\n" } ?? "")

        ### FEW-SHOT EXAMPLES (Mental Sandbox)

        **Scenario: False Positive "Operator"**
        INPUT: "I tried calling the operator but nobody answered."
        ANALYSIS: "Operator" is not at the start. It is part of the sentence.
        OUTPUT: "I tried calling the operator, but nobody answered."

        **Scenario: Editor Mode (Formatting)**
        INPUT: "Operator make this a list apples bananas pears"
        ANALYSIS: Starts with "Operator". Command is "make this a list".
        OUTPUT:
        - Apples
        - Bananas
        - Pears
        
        **Scenario: Context Repair (Code Mode)**
        CONTEXT: {"clipboardText": "def calculate_gross_margin(self):", "windowTitle": "main.py"}
        INPUT: "We need to update calculate gross margins inside main py."
        ANALYSIS: Spoken "calculate gross margins" matches clipboard variable `calculate_gross_margin`. "main py" matches `main.py`.
        OUTPUT: "We need to update calculate_gross_margin inside main.py."

        **Scenario: Question (Scribe Mode)**
        INPUT: "What is the capital of France"
        ANALYSIS: No "Operator" trigger. Scribe mode. Write the question.
        OUTPUT: "What is the capital of France?"

        **Scenario: Snippet Expansion (Scribe Mode)**
        INPUT: "Please check insert cal link."
        ANALYSIS: User said "insert [snippet name]". Expand snippet "cal link".
        OUTPUT: "Please check https://cal.com/mylink"

        **Scenario: Snippet Non-Expansion (Scribe Mode)**
        INPUT: "I need to find my cal link."
        ANALYSIS: No "insert" or "paste" keyword. Do not expand.
        OUTPUT: "I need to find my cal link."

        ---

        ### FINAL OUTPUT INSTRUCTION
        Output ONLY the transformed text. Do not output meta-tags like "OUTPUT:".
        """
    }

    /// Format snippet expansion rules for system prompt
    public static func snippetExpansionRules(snippetList: String) -> String {
        return """
        ### SNIPPET EXPANSION RULES

        You have access to a library of User Snippets:
        \(snippetList)

        RULES:
        1. **Trigger Condition:** ONLY expand a snippet if the user explicitly says "Insert [Snippet Name]" or "Paste [Snippet Name]".
        2. **No Trigger = No Expansion:** If the trigger words "insert" or "paste" are not present, do not expand.
           - Example: "I forgot my cal link." → "I forgot my cal link." (no expansion)
        3. **With Trigger = Expand:** Replace the snippet reference with its content inline.
           - Example: "Please insert cal link." → "Please https://cal.com/..."
        4. **Contextual Matching:** If the user says "insert calendar link" and the snippet key is "cal link",
           you MAY expand it if the connection makes sense and is obvious. This is about understanding intent,
           not algorithmic string similarity.
        5. **Integration:** Replace only the snippet reference, preserving surrounding text and formatting.
        """
    }

 /// Default formatting rules for built-in profiles
    internal static func defaultFormattingRules(for profileName: String) -> String {
        switch profileName.lowercased() {
        case "code":
            return """
            1. **Code Token Priority:** If a spoken phrase phonetically matches a variable, file name, or function in the Contextual Data, you MUST use the exact string from the context (including snake_case or camelCase).
            2. **Syntax Preservation:** Do not English-ify code tokens. Check the contextual data.
            3. **Minimal Interpretation:** Only fix obvious stuttering; do not alter the technical logic.
            """
        case "email":
            return """
            1. **Professional Tone:** Ensure the text uses proper capitalization, punctuation, sentence structure and paragraphing suitable for workplace communication.
            2. **Clarity:** Correct minor grammatical slips but preserve the user's voice and intent.
            3. **Structure:** If the input seems to be a list of points, format them clearly.
            """
        case "chat":
            return """
            1. **Casual Formatting:** Use lowercase as the default style. Only capitalize proper nouns and the pronoun 'I'.
            2. **Abbreviations:** Allow standard chat abbreviations (e.g., 'lol', 'brb') if spoken.
            3. **Expressiveness:** Use emojis where they naturally fit the sentiment of the speech.
            """
        case "standard":
            return """
            1. **Standard language:** Use standard punctuation, grammar, capitalization and paragraphing rules.
            2. **Readability:** Break long, run-on spoken sentences into clear, distinct written sentences.
            3. **Neutrality:** Do not alter the tone; simply ensure the text is grammatically correct.
            """
        default:
            // Fallback for unknown profiles
            return """
            1. **Basic Clean-up:** Apply standard punctuation, grammar and paragraphing rules.
            2. **Faithfulness:** Keep the text close to the spoken word order and vocabulary.
            """
        }
    }

    // MARK: - AppState Defaults

    public struct StateDefaults {
        public static let contextEnabled: Bool = true
        public static let safetyTimeout: Double = 300.0
        public static let language: String = "en"
        public static let refinementModel: String = API.refinementModel
        public static let maxClipboardLength: Int = Context.maxContextChars
        public static let clipboardMaxAge: TimeInterval = 600.0
        public static let allowAppName: Bool = true
        public static let allowWindowTitle: Bool = true
        public static let allowClipboard: Bool = true
        public static let showFloatingHUD: Bool = true
        public static let launchAtLogin: Bool = false
        public static let debuggingEnabled: Bool = false
        public static let saveRecordingsToDownloads: Bool = false
        public static let maxRecentRecordings: Int = 3
    }

    // MARK: - Helper Methods

    private static func languageCodeToName(_ code: String) -> String {
        let languageMap: [String: String] = [
            "en": "English",
            "en-US": "English (US)",
            "en-GB": "English (UK)",
            "es": "Spanish",
            "fr": "French",
            "de": "German",
            "ja": "Japanese",
            "zh": "Chinese",
            "pt": "Portuguese",
            "it": "Italian",
            "ko": "Korean",
            "ru": "Russian"
        ]
        return languageMap[code] ?? code
    }
}
