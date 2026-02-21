import XCTest
@testable import ContextScribe

final class TranscriptionServiceTests: XCTestCase {

    var service: TranscriptionService!
    var keychainService: KeychainService!

    override func setUp() {
        super.setUp()
        keychainService = KeychainService(
            serviceName: "com.contextscribe.test.transcription",
            accountName: "test-api-key"
        )
        service = TranscriptionService(keychainService: keychainService, timeout: 30.0)

        // Clean up any existing test key
        try? keychainService.deleteAPIKey()
    }

    override func tearDown() {
        try? keychainService.deleteAPIKey()
        service = nil
        keychainService = nil
        super.tearDown()
    }

    // MARK: - Initialization Tests

    func testInitialization() {
        XCTAssertNotNil(service)
    }

    func testDefaultInitialization() {
        let defaultService = TranscriptionService()
        XCTAssertNotNil(defaultService)
    }

    func testSupportsGeminiSinglePass() {
        XCTAssertTrue(
            service.supportsGeminiSinglePass(
                model: "gemini-3-flash-preview",
                baseURL: "https://generativelanguage.googleapis.com/v1beta/openai"
            )
        )
        XCTAssertFalse(
            service.supportsGeminiSinglePass(
                model: "gpt-5-nano",
                baseURL: "https://api.openai.com/v1"
            )
        )
    }

    func testSupportsOpenAISinglePass() {
        XCTAssertTrue(
            service.supportsOpenAISinglePass(
                model: "gpt-audio-mini",
                baseURL: "https://api.openai.com/v1"
            )
        )
        XCTAssertFalse(
            service.supportsOpenAISinglePass(
                model: "gpt-5-mini",
                baseURL: "https://api.openai.com/v1"
            )
        )
        XCTAssertFalse(
            service.supportsOpenAISinglePass(
                model: "gpt-audio-mini",
                baseURL: "https://generativelanguage.googleapis.com/v1beta/openai"
            )
        )
    }

    func testSupportsSinglePassAudioRefinement() {
        XCTAssertTrue(
            service.supportsSinglePassAudioRefinement(
                model: "gpt-audio-mini",
                baseURL: "https://api.openai.com/v1"
            )
        )
        XCTAssertTrue(
            service.supportsSinglePassAudioRefinement(
                model: "gemini-3-flash-preview",
                baseURL: "https://generativelanguage.googleapis.com/v1beta/openai"
            )
        )
        XCTAssertFalse(
            service.supportsSinglePassAudioRefinement(
                model: "gpt-5-mini",
                baseURL: "https://api.openai.com/v1"
            )
        )
    }

    func testSupportsAudioTranscriptionsEndpoint() {
        XCTAssertTrue(
            service.supportsAudioTranscriptionsEndpoint(baseURL: "https://api.openai.com/v1")
        )
        XCTAssertFalse(
            service.supportsAudioTranscriptionsEndpoint(
                baseURL: "https://generativelanguage.googleapis.com/v1beta/openai"
            )
        )
    }

    // MARK: - Error Handling Tests

    func testTranscribeWithoutAPIKey() async {
        // Create a temporary audio file
        let tempURL = createTestAudioFile()
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            _ = try await service.transcribe(audioFile: tempURL, language: "en")
            XCTFail("Should throw noAPIKey error")
        } catch let error as TranscriptionService.TranscriptionError {
            if case .noAPIKey = error {
                // Expected error
            } else {
                XCTFail("Wrong error type: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testTranscribeWithInvalidFile() async {
        // Setup API key
        try? keychainService.saveAPIKey("sk-test-key")

        let invalidURL = URL(fileURLWithPath: "/nonexistent/file.wav")

        do {
            _ = try await service.transcribe(audioFile: invalidURL, language: "en")
            XCTFail("Should throw invalidAudioFile error")
        } catch let error as TranscriptionService.TranscriptionError {
            if case .invalidAudioFile = error {
                // Expected error
            } else {
                XCTFail("Wrong error type: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testRefineWithoutAPIKey() async {
        let context = ContextData(
            clipboardText: "Test context",
            windowTitle: "Test Window",
            appName: "Test App",
            bundleID: "com.test.app",
            profile: .standard
        )

        do {
            _ = try await service.refine(rawText: "Test text", context: context)
            XCTFail("Should throw noAPIKey error")
        } catch let error as TranscriptionService.TranscriptionError {
            if case .noAPIKey = error {
                // Expected error
            } else {
                XCTFail("Wrong error type: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Integration Tests (Optional - requires OPENAI_API_KEY env var)

    func testRealTranscription() async throws {
        // Only run if API key is provided
        guard let apiKey = ProcessInfo.processInfo.environment["OPENAI_API_KEY"],
              !apiKey.isEmpty else {
            throw XCTSkip("Skipping integration test - OPENAI_API_KEY not set")
        }

        // Store API key
        try keychainService.saveAPIKey(apiKey)

        // Create a real audio file (would need actual audio data)
        // For now, skip this test as we don't have real audio
        throw XCTSkip("Skipping - requires real audio file")
    }

    func testRealRefinement() async throws {
        // Only run if API key is provided
        guard let apiKey = ProcessInfo.processInfo.environment["OPENAI_API_KEY"],
              !apiKey.isEmpty else {
            throw XCTSkip("Skipping integration test - OPENAI_API_KEY not set")
        }

        // Store API key
        try keychainService.saveAPIKey(apiKey)

        let context = ContextData(
            clipboardText: "Meeting with John about Project Phoenix",
            windowTitle: "Email - Draft",
            appName: "Mail",
            bundleID: "com.apple.mail",
            profile: .email
        )

        let rawText = "hey can you send me the report for project feenix"

        do {
            let refined = try await service.refine(rawText: rawText, context: context)

            // Should refine the text
            XCTAssertFalse(refined.isEmpty)
            print("Refined text: \(refined)")

        } catch {
            // If API call fails, that's okay for this test
            print("API call failed (expected in CI): \(error)")
            throw XCTSkip("API not available")
        }
    }

    func testRefinementFallback() async throws {
        // Test that refinement falls back to raw text on failure
        try keychainService.saveAPIKey("sk-invalid-key-for-testing")

        let context = ContextData.empty
        let rawText = "This is raw text"

        // Should return raw text as fallback
        let result = try await service.refine(rawText: rawText, context: context)

        // On API error, should fall back to raw text
        XCTAssertEqual(result, rawText)
    }

    // MARK: - Helper Methods

    private func createTestAudioFile() -> URL {
        let tempDir = FileManager.default.temporaryDirectory
        let fileURL = tempDir.appendingPathComponent("test-audio-\(UUID().uuidString).wav")

        // Create a small non-empty placeholder payload. For no-key tests we only
        // need the local file validation to pass before key lookup.
        try? Data([0x52, 0x49, 0x46, 0x46]).write(to: fileURL)

        return fileURL
    }
}
