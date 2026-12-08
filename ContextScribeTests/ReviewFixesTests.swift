import XCTest
@testable import ContextScribe

/// Regression tests for the December 2026 code review fixes.
final class ReviewFixesTests: XCTestCase {

    func testOpenAIKeyIsNotTreatedAsLegacyGeminiKey() {
        XCTAssertTrue(TranscriptionService.isLikelyGeminiKey("AIzaSyExample"))
        XCTAssertFalse(TranscriptionService.isLikelyGeminiKey("sk-proj-example"))
    }

    func testOpenAIKeyInProviderSlotIsNeverSentToGemini() async throws {
        // Same service and account names as the app, so this exercises the real lookup order.
        // Uses a throwaway service name to keep the user's keychain untouched.
        let keychain = KeychainService(serviceName: "com.contextscribe.test.review.slots",
                                       accountName: AppConfig.Security.openAIKeychainAccountName)
        try keychain.saveAPIKey("sk-proj-test", forAccount: AppConfig.Security.openAIKeychainAccountName)
        defer { try? keychain.deleteAPIKey(forAccount: AppConfig.Security.openAIKeychainAccountName) }
        let service = TranscriptionService(keychainService: keychain, baseURL: AppConfig.API.geminiOpenAIBaseURL)
        do {
            _ = try await service.refine(rawText: "hello", context: ContextData(), model: "gemini-2.5-flash-lite")
            XCTFail("Expected the missing Gemini key to stop the request")
        } catch TranscriptionService.TranscriptionError.noAPIKey {
            // expected: no request is made
        }
    }

    func testInvalidBaseURLThrowsInsteadOfCrashing() async throws {
        let keychain = KeychainService(serviceName: "com.contextscribe.test.review", accountName: "test-api-key")
        try keychain.saveAPIKey("sk-test")
        defer { try? keychain.deleteAPIKey() }
        let service = TranscriptionService(keychainService: keychain, baseURL: "https://localhost:invalid")
        do {
            _ = try await service.refine(rawText: "hello", context: ContextData(), model: "gpt-6-luna")
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Invalid API base URL"), "\(error)")
        }
    }

    @MainActor
    func testRetryEntriesShareOneAudioFileWithoutDeletingIt() throws {
        let manager = RecentRecordingsManager.shared
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("review-\(UUID()).wav")
        try Data("RIFF".utf8).write(to: audio)
        defer {
            manager.removeRecordings(withAudioPath: audio.path)
            try? FileManager.default.removeItem(at: audio)
        }

        manager.addRecording(text: "[Transcription failed]", modeName: "Standard", audioFilePath: audio.path)
        manager.addRecording(text: "[Transcription failed]", modeName: "Standard", audioFilePath: audio.path)
        XCTAssertEqual(manager.recordings.filter { $0.audioFilePath == audio.path }.count, 1)

        manager.removeRecordings(withAudioPath: audio.path)
        XCTAssertTrue(manager.recordings.allSatisfy { $0.audioFilePath != audio.path })
        XCTAssertTrue(FileManager.default.fileExists(atPath: audio.path), "Retry must keep the audio it is about to read")
    }
}
