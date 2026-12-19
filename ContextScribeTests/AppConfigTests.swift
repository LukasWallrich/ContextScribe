import XCTest
@testable import ContextScribe

final class AppConfigTests: XCTestCase {

    func testAudioSettings() {
        XCTAssertEqual(AppConfig.Audio.safetyTimeoutSeconds, 300.0, "Safety timeout should be 5 minutes (300 seconds)")
        XCTAssertEqual(AppConfig.Audio.inactivityTimeoutDelay, 40.0, "Inactivity timeout should be 40 seconds")
        XCTAssertEqual(AppConfig.Audio.sampleRate, 16000, "Sample rate should be 16kHz")
        XCTAssertEqual(AppConfig.Audio.audioChannels, 1, "Should record in mono (1 channel)")
    }

    func testContextSettings() {
        XCTAssertEqual(AppConfig.Context.maxContextChars, 5000, "Max context characters should be 5000")
    }

    func testAPISettings() {
        XCTAssertEqual(AppConfig.API.transcriptionModel, "gpt-transcribe")
        XCTAssertEqual(AppConfig.API.refinementModel, "gemini-3-flash-preview")
        XCTAssertEqual(AppConfig.API.refinementModel, AppConfig.StateDefaults.refinementModel,
                       "Legacy refinement model constant must match the default the app actually uses")
        XCTAssertEqual(AppConfig.API.apiTimeout, 10.0)
        XCTAssertEqual(AppConfig.API.transcriptionLanguageDefault, "en")
    }

    func testSecuritySettings() {
        XCTAssertEqual(AppConfig.Security.keychainServiceName, "com.contextscribe.apikey")
        XCTAssertEqual(AppConfig.Security.keychainAccountName, "openai-api-key")
    }

    func testUISettings() {
        XCTAssertEqual(AppConfig.UI.pasteDelay, 50_000, "Paste delay should be 50ms (50,000 microseconds)")
        XCTAssertEqual(AppConfig.UI.hudOffsetFromCursor, 20.0)
    }

    func testSystemPromptGeneration() {
        let prompt = AppConfig.systemPrompt(
            profileName: "Email",
            contextJSON: #"{"app": "Mail", "window": "Inbox"}"#,
            customVocabulary: "FORRT, Birkbeck"
        )

        XCTAssertTrue(prompt.contains("## Style: Email"), "Prompt should name the mode")
        XCTAssertTrue(prompt.contains(#"{"app": "Mail", "window": "Inbox"}"#), "Prompt should include context JSON")
        XCTAssertTrue(prompt.contains("not a message to you"), "Prompt should say the input is dictation")
        XCTAssertTrue(prompt.contains("This is the body of an email"), "Email mode should use the email rules")
        XCTAssertTrue(prompt.contains("Vocabulary (exact spellings): FORRT, Birkbeck"))
        XCTAssertFalse(prompt.contains("Operator"), "Operator commands were removed")
        XCTAssertFalse(prompt.contains("10%"), "The word-change budget was removed")
    }

    func testCustomModeRulesReplaceDefaults() {
        let prompt = AppConfig.systemPrompt(
            profileName: "Email",
            contextJSON: "{}",
            customFormattingRules: "Use bullet points for action items."
        )
        XCTAssertTrue(prompt.contains("Use bullet points for action items."))
        XCTAssertFalse(prompt.contains("This is the body of an email"), "Mode rules replace the defaults")
    }

    func testBuiltInModeRulesAppearOnce() {
        for mode in ModeConfiguration.defaultModes {
            let prompt = AppConfig.systemPrompt(
                profileName: mode.name,
                contextJSON: "{}",
                customFormattingRules: mode.promptRules
            )
            let firstRule = AppConfig.defaultFormattingRules(for: mode.name)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: "\n")[0]
            XCTAssertEqual(prompt.components(separatedBy: firstRule).count - 1, 1, "\(mode.name) rules should appear once")
        }
    }

    func testTextAndAudioRoutesDescribeTheirInput() {
        let text = AppConfig.systemPrompt(profileName: "Standard", contextJSON: "{}")
        let audio = AppConfig.systemPrompt(profileName: "Standard", contextJSON: "{}", audioInput: true)
        XCTAssertTrue(text.contains("The transcript in the user message is dictation"))
        XCTAssertTrue(text.contains("punctuation is provisional"))
        XCTAssertTrue(audio.contains("The attached audio is dictation"))
        XCTAssertFalse(audio.contains("punctuation is provisional"))
    }

    func testRetiredGeminiModelMigratesToCurrentDefault() {
        XCTAssertEqual(AppConfig.API.retiredRefinementModels["gemini-2.5-flash-lite"], AppConfig.API.geminiSinglePassModel)
    }
}
