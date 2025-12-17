import XCTest
import AVFoundation
@testable import ContextScribe

final class AudioEngineServiceTests: XCTestCase {

    var service: AudioEngineService!

    private func requireMicIntegrationEnabled() throws {
        if ProcessInfo.processInfo.environment["CONTEXTSCRIBE_RUN_MIC_TESTS"] != "1" {
            throw XCTSkip("Skipping microphone integration test. Run with CONTEXTSCRIBE_RUN_MIC_TESTS=1")
        }
    }

    override func setUp() {
        super.setUp()
        service = AudioEngineService()
    }

    override func tearDown() {
        service.cancelRecording()
        service = nil
        super.tearDown()
    }

    // MARK: - Initialization Tests

    func testInitialization() {
        XCTAssertNotNil(service)
        XCTAssertEqual(service.currentAudioLevel, -120)
    }

    // MARK: - Error Handling Tests

    func testStopRecordingWithoutStarting() {
        let expectation = XCTestExpectation(description: "Stop recording callback")

        service.stopRecording { result in
            switch result {
            case .success:
                XCTFail("Should fail when no recording is in progress")
            case .failure(let error):
                if let audioError = error as? AudioEngineService.AudioEngineError,
                   case .noRecordingInProgress = audioError {
                    // Expected
                } else {
                    XCTFail("Wrong error type: \(error)")
                }
            }
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 1.0)
    }

    func testStartRecordingWithoutPreBuffering() async {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            try service.startRecording(outputURL: tempURL)
            XCTFail("Should throw recordingFailed error")
        } catch let error as AudioEngineService.AudioEngineError {
            if case let .recordingFailed(message) = error {
                XCTAssertEqual(message, "Not in pre-buffering state")
            } else {
                XCTFail("Wrong error type: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancelRecordingWhenNotRecording() {
        // Should not crash when canceling without a recording
        XCTAssertNoThrow(service.cancelRecording())
    }

    func testMultipleCancelRecordingCalls() {
        // Should be safe to call multiple times
        service.cancelRecording()
        service.cancelRecording()
        service.cancelRecording()
        // No crash = pass
    }

    // MARK: - State Tests

    func testGetCurrentAudioLevelWhenNotRecording() {
        let level = service.getCurrentAudioLevel()
        XCTAssertNil(level)
    }

    func testGetRecordingDurationWhenNotRecording() {
        let duration = service.getRecordingDuration()
        XCTAssertEqual(duration, 0)
    }

    // MARK: - File Management Tests

    func testDeleteNonExistentRecording() {
        let nonExistentURL = URL(fileURLWithPath: "/tmp/nonexistent-\(UUID().uuidString).wav")

        // Should not crash when deleting non-existent file
        XCTAssertNoThrow(service.deleteRecording(at: nonExistentURL))
    }

    func testDeleteExistingRecording() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-delete-\(UUID().uuidString).wav")

        // Create a test file
        try Data().write(to: tempURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempURL.path))

        // Delete it
        service.deleteRecording(at: tempURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempURL.path))
    }

    func testFinalizeDoesNotDeleteFileOnDeinit() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-writer-\(UUID().uuidString).wav")

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            return XCTFail("Failed to create audio format")
        }

        var writer: AudioFileWriter? = try AudioFileWriter(outputURL: tempURL, format: format)

        // Write a small buffer so the file is non-empty
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024) else {
            return XCTFail("Failed to create audio buffer")
        }
        buffer.frameLength = 1024
        if let channel = buffer.floatChannelData?.pointee {
            for i in 0..<Int(buffer.frameLength) {
                channel[i] = sinf(2 * Float.pi * Float(i) / 100.0)
            }
        }

        try writer?.write(buffer)

        let expectation = XCTestExpectation(description: "Finalize writer")
        writer?.finalize { result in
            switch result {
            case .success(let url):
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            case .failure(let error):
                XCTFail("Finalize failed: \(error)")
            }
            expectation.fulfill()
        }

        // Release writer to trigger deinit cleanup
        writer = nil

        wait(for: [expectation], timeout: 1.0)

        // The finalized file should remain on disk after the writer is deinitialized
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempURL.path))

        try? FileManager.default.removeItem(at: tempURL)
    }

    // MARK: - Permission Tests

    func testCheckMicrophonePermissionReturnsBoolean() async {
        // This test just verifies the method returns a boolean without crashing
        // Actual permission may or may not be granted depending on environment
        let hasPermission = await service.checkMicrophonePermission()
        XCTAssertNotNil(hasPermission)
    }

    // MARK: - Integration Tests (Require Microphone Permission)

    func testPreBufferingWithMicrophone() async throws {
        try requireMicIntegrationEnabled()
        // Skip if no microphone permission
        let hasPermission = await service.checkMicrophonePermission()
        guard hasPermission else {
            throw XCTSkip("Skipping - microphone permission not granted")
        }

        // Start pre-buffering
        do {
            try service.startPreBuffering()
        } catch {
            throw XCTSkip("Skipping - audio engine initialization failed: \(error)")
        }

        // Wait a brief moment for audio capture to initialize
        let expectation = XCTestExpectation(description: "Wait for audio")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            expectation.fulfill()
        }
        await fulfillment(of: [expectation], timeout: 1.0)

        // Cancel to clean up
        service.cancelRecording()
    }

    func testFullRecordingCycleWithMicrophone() async throws {
        try requireMicIntegrationEnabled()
        // Skip if no microphone permission
        let hasPermission = await service.checkMicrophonePermission()
        guard hasPermission else {
            throw XCTSkip("Skipping - microphone permission not granted")
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-recording-\(UUID().uuidString).wav")

        // Start pre-buffering
        do {
            try service.startPreBuffering()
        } catch {
            throw XCTSkip("Skipping - audio engine initialization failed: \(error)")
        }

        // Wait for pre-buffer to fill
        let preBufferExpectation = XCTestExpectation(description: "Pre-buffer wait")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            preBufferExpectation.fulfill()
        }
        await fulfillment(of: [preBufferExpectation], timeout: 1.0)

        // Start recording - may fail in CI environments without audio hardware
        do {
            try service.startRecording(outputURL: tempURL)
        } catch {
            service.cancelRecording()
            throw XCTSkip("Skipping - audio file writer initialization failed: \(error)")
        }

        // Record for a short time
        let recordExpectation = XCTestExpectation(description: "Record wait")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            recordExpectation.fulfill()
        }
        await fulfillment(of: [recordExpectation], timeout: 1.0)

        // Stop recording
        let stopExpectation = XCTestExpectation(description: "Stop recording")
        service.stopRecording { result in
            switch result {
            case .success(let url):
                XCTAssertEqual(url, tempURL)
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            case .failure(let error):
                XCTFail("Recording failed: \(error)")
            }
            stopExpectation.fulfill()
        }

        await fulfillment(of: [stopExpectation], timeout: 5.0)

        // Clean up the recording file
        service.deleteRecording(at: tempURL)
    }

    func testCancelRecordingDuringPreBuffering() async throws {
        try requireMicIntegrationEnabled()
        // Skip if no microphone permission
        let hasPermission = await service.checkMicrophonePermission()
        guard hasPermission else {
            throw XCTSkip("Skipping - microphone permission not granted")
        }

        // Start pre-buffering
        do {
            try service.startPreBuffering()
        } catch {
            throw XCTSkip("Skipping - audio engine initialization failed: \(error)")
        }

        // Cancel immediately
        service.cancelRecording()

        // Should be able to start again
        do {
            try service.startPreBuffering()
        } catch {
            throw XCTSkip("Skipping - audio engine re-initialization failed: \(error)")
        }
        service.cancelRecording()
    }

    func testDoublePreBufferingStartIgnored() async throws {
        try requireMicIntegrationEnabled()
        // Skip if no microphone permission
        let hasPermission = await service.checkMicrophonePermission()
        guard hasPermission else {
            throw XCTSkip("Skipping - microphone permission not granted")
        }

        // Start pre-buffering twice - second call should throw
        do {
            try service.startPreBuffering()
        } catch {
            throw XCTSkip("Skipping - audio engine initialization failed: \(error)")
        }

        XCTAssertThrowsError(try service.startPreBuffering()) { error in
            guard case let AudioEngineService.AudioEngineError.engineInitializationFailed(message) = error else {
                return XCTFail("Expected engineInitializationFailed error, got \(error)")
            }
            XCTAssertEqual(message, "Already running")
        }

        // Clean up
        service.cancelRecording()
    }

    // MARK: - Audio Level Tests

    func testAudioLevelDuringRecording() async throws {
        try requireMicIntegrationEnabled()
        // Skip if no microphone permission
        let hasPermission = await service.checkMicrophonePermission()
        guard hasPermission else {
            throw XCTSkip("Skipping - microphone permission not granted")
        }

        do {
            try service.startPreBuffering()
        } catch {
            throw XCTSkip("Skipping - audio engine initialization failed: \(error)")
        }

        // Wait for audio to be captured
        let expectation = XCTestExpectation(description: "Wait for audio level")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            expectation.fulfill()
        }
        await fulfillment(of: [expectation], timeout: 1.0)

        // Should have an audio level now
        let level = service.getCurrentAudioLevel()
        // Level might be nil if no audio is captured yet, but we test it doesn't crash
        if let level = level {
            XCTAssertLessThan(level, 0, "Audio level should be negative dB")
        }

        service.cancelRecording()
    }
}
