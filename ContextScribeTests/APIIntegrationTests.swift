import XCTest
@testable import ContextScribe

/// Integration tests for OpenAI API calls
/// Run with: OPENAI_API_KEY="sk-..." swift test --filter APIIntegrationTests
final class APIIntegrationTests: XCTestCase {

    var transcriptionService: TranscriptionService!
    var keychainService: KeychainService!

    override func setUp() {
        super.setUp()
        // Use test-specific keychain to avoid conflicts
        keychainService = KeychainService(
            serviceName: "com.contextscribe.test.integration",
            accountName: "test-api-key"
        )
        transcriptionService = TranscriptionService(keychainService: keychainService, timeout: 30.0)

        // Clean up and setup API key from environment
        try? keychainService.deleteAPIKey()
        if let apiKey = ProcessInfo.processInfo.environment["OPENAI_API_KEY"] {
            try? keychainService.saveAPIKey(apiKey)
        }
    }

    override func tearDown() {
        try? keychainService.deleteAPIKey()
        transcriptionService = nil
        keychainService = nil
        super.tearDown()
    }

    // MARK: - Helper

    private func requireAPIKey() throws {
        guard let apiKey = ProcessInfo.processInfo.environment["OPENAI_API_KEY"],
              !apiKey.isEmpty else {
            throw XCTSkip("OPENAI_API_KEY not set. Run with: OPENAI_API_KEY='sk-...' swift test --filter APIIntegrationTests")
        }
        // Verify key is saved
        guard keychainService.hasAPIKey() else {
            throw XCTSkip("Failed to save API key to keychain")
        }
    }

    // MARK: - Refinement Tests

    func testRefinementWithStandardProfile() async throws {
        try requireAPIKey()

        let context = ContextData(
            clipboardText: nil,
            windowTitle: "Notes",
            appName: "Notes",
            bundleID: "com.apple.Notes",
            profile: .standard
        )

        let rawText = "hello world this is a test of the refinement API"
        let refined = try await transcriptionService.refine(rawText: rawText, context: context)

        XCTAssertFalse(refined.isEmpty, "Refined text should not be empty")
        print("Standard refinement: '\(rawText)' -> '\(refined)'")
    }

    func testRefinementWithEmailProfile() async throws {
        try requireAPIKey()

        let context = ContextData(
            clipboardText: "Meeting with Dr. Smith about Project Phoenix",
            windowTitle: "Compose Email",
            appName: "Mail",
            bundleID: "com.apple.mail",
            profile: .email
        )

        let rawText = "hi doctor smith i wanted to follow up on project feenix from our meeting"
        let refined = try await transcriptionService.refine(rawText: rawText, context: context)

        XCTAssertFalse(refined.isEmpty, "Refined text should not be empty")
        // Should pick up correct spelling from context
        print("Email refinement: '\(rawText)' -> '\(refined)'")

        // Verify entity repair worked (Phoenix should be correctly spelled)
        let containsPhoenix = refined.lowercased().contains("phoenix")
        XCTAssertTrue(containsPhoenix, "Should correct 'feenix' to 'Phoenix' based on context")
    }

    func testRefinementWithCodeProfile() async throws {
        try requireAPIKey()

        let context = ContextData(
            clipboardText: "func calculateTotal(_ items: [Item]) -> Double",
            windowTitle: "main.swift",
            appName: "Xcode",
            bundleID: "com.apple.dt.Xcode",
            profile: .code
        )

        let rawText = "let result equals calculate total of items"
        let refined = try await transcriptionService.refine(rawText: rawText, context: context)

        XCTAssertFalse(refined.isEmpty, "Refined text should not be empty")
        print("Code refinement: '\(rawText)' -> '\(refined)'")
    }

    func testRefinementWithChatProfile() async throws {
        try requireAPIKey()

        let context = ContextData(
            clipboardText: nil,
            windowTitle: "Slack - #general",
            appName: "Slack",
            bundleID: "com.tinyspeck.slackmacgap",
            profile: .chat
        )

        let rawText = "hey everyone just wanted to check in about the project"
        let refined = try await transcriptionService.refine(rawText: rawText, context: context)

        XCTAssertFalse(refined.isEmpty, "Refined text should not be empty")
        print("Chat refinement: '\(rawText)' -> '\(refined)'")

        // Chat profile should use lowercase and remove trailing period
        let endsWithPeriod = refined.hasSuffix(".")
        XCTAssertFalse(endsWithPeriod, "Chat profile should not end with period")
    }

    // MARK: - Transcription Tests

    func testTranscriptionWithValidAudioFile() async throws {
        try requireAPIKey()

        // Create a test audio file with actual audio data
        // For real testing, you would need an actual audio file
        // This test verifies the API call structure works
        let testAudioURL = createMinimalTestAudioFile()
        guard let audioURL = testAudioURL else {
            throw XCTSkip("Could not create test audio file")
        }
        defer { try? FileManager.default.removeItem(at: audioURL) }

        do {
            let transcription = try await transcriptionService.transcribe(
                audioFile: audioURL,
                language: "en"
            )
            // Empty/minimal audio file may return empty transcription
            print("Transcription result: '\(transcription)'")
        } catch let error as TranscriptionService.TranscriptionError {
            // API errors are expected for minimal test files
            print("Expected API error for minimal test file: \(error)")
        }
    }

    // MARK: - Error Handling Tests

    func testAPIErrorHandling() async throws {
        // Test with an invalid API key
        try keychainService.saveAPIKey("sk-invalid-test-key-12345")

        let context = ContextData.empty
        let rawText = "test text"

        // Should fall back to raw text on API error
        let result = try await transcriptionService.refine(rawText: rawText, context: context)
        XCTAssertEqual(result, rawText, "Should fall back to raw text on API error")
    }

    // MARK: - Performance Tests

    func testRefinementLatency() async throws {
        try requireAPIKey()

        let context = ContextData(
            clipboardText: nil,
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .standard
        )

        let rawText = "this is a quick test message"

        let startTime = Date()
        _ = try await transcriptionService.refine(rawText: rawText, context: context)
        let elapsed = Date().timeIntervalSince(startTime)

        print("Refinement latency: \(elapsed)s")
        XCTAssertLessThan(elapsed, 10.0, "Refinement should complete within 10 seconds")
    }

    // MARK: - Helpers

    private func createMinimalTestAudioFile() -> URL? {
        // Create a minimal valid audio file for testing
        // This is a very short silence file
        let tempDir = FileManager.default.temporaryDirectory
        let fileURL = tempDir.appendingPathComponent("test-audio-\(UUID().uuidString).m4a")

        // For proper testing, you would generate actual audio data
        // For now, we create an empty file (will likely fail transcription but tests the flow)
        guard FileManager.default.createFile(atPath: fileURL.path, contents: Data(), attributes: nil) else {
            return nil
        }

        return fileURL
    }
}
