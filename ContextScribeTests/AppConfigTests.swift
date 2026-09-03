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

    func testUISettings() {
        XCTAssertEqual(AppConfig.UI.pasteDelay, 50_000, "Paste delay should be 50ms (50,000 microseconds)")
        XCTAssertEqual(AppConfig.UI.hudOffsetFromCursor, 20.0)
    }

    func testLocalRefinementInstructions() {
        let instructions = AppConfig.localRefinementInstructions(
            profileName: "Email",
            contextJSON: #"{"app": "Mail", "window": "Inbox"}"#,
            customFormattingRules: "Use bullet points for action items."
        )

        XCTAssertTrue(instructions.contains("dictation cleanup filter"), "Cleanup mode should frame the task as a filter")
        XCTAssertTrue(instructions.contains("Style (profile: Email):"), "Instructions should include profile name")
        XCTAssertTrue(instructions.contains(#"{"app": "Mail", "window": "Inbox"}"#), "Instructions should include context JSON")
        XCTAssertTrue(instructions.contains("Professional Layout"), "Instructions should include profile formatting rules")
        XCTAssertTrue(instructions.contains("Mode-Specific Rules:"), "Instructions should include custom mode rules section")
        XCTAssertTrue(instructions.contains("Use bullet points for action items."), "Instructions should include custom mode rules")
        XCTAssertTrue(instructions.contains("Reply with ONLY the cleaned transcript."), "Instructions should end with output constraint")
    }

    func testLocalRefinementInstructionsWithVocabularyAndSnippets() {
        let instructions = AppConfig.localRefinementInstructions(
            profileName: "Standard",
            contextJSON: "{}",
            customVocabulary: "Kubernetes, SwiftUI",
            snippetExpansionRules: "Expand \"insert cal link\" to the calendar URL."
        )

        XCTAssertTrue(instructions.contains("Additional Vocabulary:\nKubernetes, SwiftUI"))
        XCTAssertTrue(instructions.contains("Expand \"insert cal link\""))
    }
}
