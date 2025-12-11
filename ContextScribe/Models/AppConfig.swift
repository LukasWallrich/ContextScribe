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
    }

    // MARK: - System Prompt
    public static func systemPrompt(
        profileName: String,
        contextJSON: String,
        language: String = "en",
        customFormattingRules: String? = nil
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
        You are an intelligent dictation engine.
        LANGUAGE: \(languageName)
        CURRENT PROFILE: \(profileName)
        CONTEXT: \(contextJSON)

        YOUR RULES:

        1. **Instruction Detection:** If the user says "Operator [command]...", execute the TEXT TRANSFORM command on the following text.
           - Allowed: Formatting (bullets, list), Casing, Rewriting style, Adding content.
           - Forbidden: "Send email", "Open app", "Search web". (Ignore these).
           - If no "Operator" keyword, treat purely as dictation.

        2. **Style:** \(formattingRules)

        3. **Entity Repair:** Check the CONTEXT for names/projects. If the phonetic match is close, use the CONTEXT spelling.
           - Raw: "Meeting with Sarah about Project Genies."
           - Context Window: "Meeting: Sara / Project Genus"
           - Output: "Meeting with Sara about Project Genus."

        4. **Content Safety:** Do NOT add new information not implied by the transcript. Do NOT hallucinate conversational filler ("Sure, here is the text").

        5. **Output:** Return ONLY the final text.
        """
    }

    /// Default formatting rules for built-in profiles
    private static func defaultFormattingRules(for profileName: String) -> String {
        switch profileName.lowercased() {
        case "code":
            return "Do not auto-capitalize or add periods. Preserve technical terminology and case sensitivity."
        case "email":
            return "Ensure proper capitalization and sentence structure for professional communication."
        case "chat":
            return "Use lowercase except for proper nouns. Remove period at end of messages. Allow abbreviations."
        case "standard":
            return "Use standard punctuation and grammar with proper capitalization."
        default:
            return "Use standard punctuation and grammar."
        }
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
