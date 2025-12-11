import XCTest
@testable import ContextScribe

final class AppConfigTests: XCTestCase {

    func testAudioSettings() {
        XCTAssertEqual(AppConfig.Audio.safetyTimeoutSeconds, 300.0, "Safety timeout should be 5 minutes (300 seconds)")
        XCTAssertEqual(AppConfig.Audio.silenceThreshold, -45.0, "Silence threshold should be -45dB")
        XCTAssertEqual(AppConfig.Audio.silenceDuration, 2.0, "Silence duration should be 2.0 seconds")
        XCTAssertEqual(AppConfig.Audio.sampleRate, 16000, "Sample rate should be 16kHz")
        XCTAssertEqual(AppConfig.Audio.audioChannels, 1, "Should record in mono (1 channel)")
    }

    func testContextSettings() {
        XCTAssertEqual(AppConfig.Context.maxContextChars, 5000, "Max context characters should be 5000")
    }

    func testAPISettings() {
        XCTAssertEqual(AppConfig.API.transcriptionModel, "gpt-4o-transcribe")
        XCTAssertEqual(AppConfig.API.refinementModel, "gpt-5-nano")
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
            contextJSON: #"{"app": "Mail", "window": "Inbox"}"#
        )

        XCTAssertTrue(prompt.contains("**Active Style Profile:** Email"), "Prompt should include profile name")
        XCTAssertTrue(prompt.contains(#"{"app": "Mail", "window": "Inbox"}"#), "Prompt should include context JSON")
        XCTAssertTrue(prompt.contains("CONTEXTUAL DATA"), "Prompt should include contextual data section")
        XCTAssertTrue(prompt.contains("PRIME DIRECTIVE: THE SEPARATION OF POWERS"), "Prompt should include mode separation")
        XCTAssertTrue(prompt.contains("SCRIBE"), "Prompt should include scribe mode")
        XCTAssertTrue(prompt.contains("EDITOR"), "Prompt should include editor mode")
        XCTAssertTrue(prompt.contains("Formatting Rules:"), "Prompt should include profile formatting rules")
    }

    func testSystemPromptWithDifferentProfiles() {
        let codePrompt = AppConfig.systemPrompt(profileName: "Code", contextJSON: "{}")
        XCTAssertTrue(codePrompt.contains("**Active Style Profile:** Code"))

        let chatPrompt = AppConfig.systemPrompt(profileName: "Chat", contextJSON: "{}")
        XCTAssertTrue(chatPrompt.contains("**Active Style Profile:** Chat"))
    }
}
