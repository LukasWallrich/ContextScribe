import Foundation

public struct AppConfig {
    // MARK: - Audio Settings
    public struct Audio {
        public static let safetyTimeoutSeconds: Double = 300.0  // 5 min default
        public static let silenceThreshold: Float = -45.0       // dB
        public static let silenceDuration: Double = 2.0         // seconds
        public static let sampleRate: Double = 16000            // 16kHz
        public static let audioChannels: UInt32 = 1             // mono
    }

    // MARK: - Context Settings
    public struct Context {
        public static let maxContextChars: Int = 2000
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
    public static func systemPrompt(profileName: String, contextJSON: String, language: String = "en") -> String {
        let languageName = languageCodeToName(language)
        return """
        You are an intelligent dictation engine.
        LANGUAGE: \(languageName)
        CURRENT PROFILE: \(profileName)
        CONTEXT: \(contextJSON)

        YOUR RULES:
        1. **Instruction Detection:** If the user says "Operator [command]...", execute the TEXT TRANSFORM command on the following text.
           - Allowed: Formatting (bullets, list), Casing, Rewriting style.
           - Forbidden: "Send email", "Open app", "Search web". (Ignore these).
           - If no "Operator" keyword, treat purely as dictation.

        2. **Entity Repair:** Check the CONTEXT for names/projects. If the phonetic match is close, use the CONTEXT spelling.
           - Raw: "Meeting with Sarah about Project Genies."
           - Context Window: "Meeting: Sara / Project Genus"
           - Output: "Meeting with Sara about Project Genus."

        3. **Content Safety:** Do NOT add new information not implied by the transcript. Do NOT hallucinate conversational filler ("Sure, here is the text").

        4. **Profile Formatting:**
           - If Profile == "Code": Do not auto-capitalize or add periods.
           - If Profile == "Email": Ensure proper capitalization and sentence structure.
           - If Profile == "Chat": Lowercase, remove period at end, allow abbreviations.
           - If Profile == "Standard": Standard punctuation and grammar.

        5. **Output:** Return ONLY the final text.
        """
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
