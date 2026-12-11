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
        XCTAssertEqual(AppConfig.API.refinementModel, "gemini-2.5-flash-lite")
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
            customFormattingRules: "Use bullet points for action items."
        )

        XCTAssertTrue(prompt.contains("**Active Style Profile: Email**"), "Prompt should include profile name")
        XCTAssertTrue(prompt.contains(#"{"app": "Mail", "window": "Inbox"}"#), "Prompt should include context JSON")
        XCTAssertTrue(prompt.contains("### CANONICAL TOKENS"), "Prompt should include contextual data section")
        XCTAssertTrue(prompt.contains("### MODE 1: SCRIBE"), "Prompt should include mode separation")
        XCTAssertTrue(prompt.contains("SCRIBE"), "Prompt should include scribe mode")
        XCTAssertTrue(prompt.contains("EDITOR"), "Prompt should include editor mode")
        XCTAssertTrue(prompt.contains("### MODE DETECTION"), "Prompt should include mode detection section")
        XCTAssertTrue(prompt.contains("**Professional Layout:**"), "Prompt should include profile formatting rules")
        XCTAssertTrue(prompt.contains("**Mode-Specific Rules:**"), "Prompt should include custom mode rules section")
        XCTAssertTrue(prompt.contains("Use bullet points for action items."), "Prompt should include custom mode rules")
    }

    func testUneditedBuiltInModeRulesAreNotRepeated() {
        for mode in ModeConfiguration.defaultModes {
            let prompt = AppConfig.systemPrompt(
                profileName: mode.name,
                contextJSON: "{}",
                customFormattingRules: mode.promptRules
            )
            XCTAssertFalse(prompt.contains("**Mode-Specific Rules:**"), "\(mode.name) rules should appear once")
            let firstRule = AppConfig.defaultFormattingRules(for: mode.name)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: "\n")[0]
            XCTAssertEqual(prompt.components(separatedBy: firstRule).count - 1, 1, "\(mode.name) rules should appear once")
        }
    }

    func testSystemPromptWithOperatorDisabled() {
        let prompt = AppConfig.systemPrompt(
            profileName: "Standard",
            contextJSON: "{}",
            operatorEnabled: false
        )

        XCTAssertFalse(prompt.contains("### MODE DETECTION"), "Prompt should not include MODE DETECTION when operator is disabled")
        XCTAssertFalse(prompt.contains("### MODE 1: SCRIBE"), "Prompt should not use numbered mode heading when operator is disabled")
        XCTAssertFalse(prompt.contains("### MODE 2: EDITOR"), "Prompt should not include EDITOR mode when operator is disabled")
        XCTAssertFalse(prompt.contains("EDITOR"), "Prompt should not mention EDITOR when operator is disabled")
        XCTAssertTrue(prompt.contains("### SCRIBE"), "Prompt should include plain SCRIBE heading when operator is disabled")
        XCTAssertTrue(prompt.contains("### CANONICAL TOKENS"), "Prompt should still include CANONICAL TOKENS section")
        XCTAssertTrue(prompt.contains("### FINAL OUTPUT INSTRUCTION"), "Prompt should still include FINAL OUTPUT INSTRUCTION")
    }

    func testSystemPromptWithDifferentProfiles() {
        let codePrompt = AppConfig.systemPrompt(profileName: "Code", contextJSON: "{}")
        XCTAssertTrue(codePrompt.contains("**Active Style Profile: Code**"))

        let chatPrompt = AppConfig.systemPrompt(profileName: "Chat", contextJSON: "{}")
        XCTAssertTrue(chatPrompt.contains("**Active Style Profile: Chat**"))
    }
}
