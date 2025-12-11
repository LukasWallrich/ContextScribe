import XCTest
@testable import ContextScribe

final class AudioLevelMonitorTests: XCTestCase {

    var monitor: AudioLevelMonitor!

    override func setUp() {
        super.setUp()
        // Use shorter timeouts for testing to avoid slow tests
        monitor = AudioLevelMonitor(
            voiceThreshold: -40.0,
            voiceDetectionDuration: 0.3,
            inactivityPromptDelay: 1.5,      // Reduced from 30s for testing
            inactivityTimeoutDelay: 2.5,     // Reduced from 40s for testing
            safetyTimeout: 10.0
        )
    }

    override func tearDown() {
        monitor.stopMonitoring()
        monitor = nil
        super.tearDown()
    }

    // MARK: - Initialization Tests

    func testInitialization() {
        XCTAssertEqual(monitor.currentLevel, 0)
        XCTAssertEqual(monitor.silenceDuration, 0)
        XCTAssertEqual(monitor.totalDuration, 0)
    }

    func testDefaultInitialization() {
        let defaultMonitor = AudioLevelMonitor()
        XCTAssertEqual(defaultMonitor.currentLevel, 0)
    }

    // MARK: - Monitoring Tests

    func testStartMonitoring() {
        monitor.startMonitoring()
        XCTAssertEqual(monitor.totalDuration, 0, accuracy: 0.1)
    }

    func testStopMonitoring() {
        monitor.startMonitoring()
        monitor.stopMonitoring()
        // Should not crash
    }

    // MARK: - Level Update Tests

    func testUpdateLevelAboveThreshold() {
        monitor.startMonitoring()
        monitor.updateLevel(-30.0) // Above -45 threshold

        XCTAssertEqual(monitor.currentLevel, -30.0)
        XCTAssertEqual(monitor.silenceDuration, 0)
    }

    func testUpdateLevelBelowThreshold() {
        monitor.startMonitoring()
        monitor.updateLevel(-50.0) // Below -45 threshold

        XCTAssertEqual(monitor.currentLevel, -50.0)
    }

    func testMultipleLevelUpdates() {
        monitor.startMonitoring()

        monitor.updateLevel(-30.0)
        XCTAssertEqual(monitor.currentLevel, -30.0)

        monitor.updateLevel(-50.0)
        XCTAssertEqual(monitor.currentLevel, -50.0)

        monitor.updateLevel(-40.0)
        XCTAssertEqual(monitor.currentLevel, -40.0)
    }

    // MARK: - Voice Detection Tests

    func testVoiceDetection() {
        let expectation = XCTestExpectation(description: "Voice detected")

        monitor.onVoiceDetected = {
            expectation.fulfill()
        }

        monitor.startMonitoring()
        // Update with level above threshold for voice detection duration (0.3s)
        monitor.updateLevel(-30.0) // Above -40 threshold

        // Wait for voice detection duration (0.3s) plus buffer
        wait(for: [expectation], timeout: 1.0)
    }

    // MARK: - Inactivity Detection Tests

    func testInactivityPrompt() {
        let expectation = XCTestExpectation(description: "Inactivity prompt triggered")

        monitor.onInactivityPrompt = {
            expectation.fulfill()
        }

        monitor.startMonitoring()
        monitor.updateLevel(-50.0) // Below threshold

        // Wait for inactivity prompt delay (1.5s in test config) plus buffer
        wait(for: [expectation], timeout: 2.5)
    }

    func testInactivityTimeout() {
        let expectation = XCTestExpectation(description: "Inactivity timeout triggered")

        monitor.onInactivityTimeout = {
            expectation.fulfill()
        }

        monitor.startMonitoring()
        monitor.updateLevel(-50.0) // Below threshold

        // Wait for inactivity timeout (2.5s in test config) plus buffer
        wait(for: [expectation], timeout: 4.0)
    }

    func testNoTimeoutWhenAboveThreshold() {
        var timeoutTriggered = false

        monitor.onInactivityTimeout = {
            timeoutTriggered = true
        }

        monitor.startMonitoring()
        monitor.updateLevel(-30.0) // Above threshold

        // Wait longer than inactivity timeout and verify it was not triggered
        let expectation = XCTestExpectation(description: "Wait period")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 4.0)
        XCTAssertFalse(timeoutTriggered)
    }

    // MARK: - Safety Timeout Tests

    func testSafetyTimeout() {
        let expectation = XCTestExpectation(description: "Safety timeout triggered")

        monitor.onSafetyTimeout = {
            expectation.fulfill()
        }

        monitor.startMonitoring()
        monitor.updateLevel(-30.0) // Keep above silence threshold

        // Wait for safety timeout (10s)
        wait(for: [expectation], timeout: 11.0)
    }

    func testGetRemainingTime() {
        monitor.startMonitoring()

        // Should have approximately 10s remaining initially
        if let remaining = monitor.getRemainingTime() {
            XCTAssertGreaterThan(remaining, 9.0)
            XCTAssertLessThanOrEqual(remaining, 10.0)
        } else {
            XCTFail("Should return remaining time")
        }
    }

    func testGetRemainingTimeWhenNotMonitoring() {
        XCTAssertNil(monitor.getRemainingTime())
    }

    // MARK: - Silence State Tests

    func testIsInSilence() {
        // Use a monitor with longer timeout so we can test isInSilence before auto-stop
        let testMonitor = AudioLevelMonitor(
            voiceThreshold: -40.0,
            voiceDetectionDuration: 0.3,
            inactivityPromptDelay: 1.0,      // Short prompt delay for quick test
            inactivityTimeoutDelay: 10.0,    // Long timeout so monitor doesn't auto-stop
            safetyTimeout: 30.0
        )
        defer { testMonitor.stopMonitoring() }

        testMonitor.startMonitoring()
        testMonitor.updateLevel(-50.0) // Below threshold

        XCTAssertFalse(testMonitor.isInSilence()) // Not enough time has passed

        // Wait for inactivity prompt duration (1.0s) plus buffer
        let expectation = XCTestExpectation(description: "Wait for inactivity prompt threshold")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 2.5)
        XCTAssertTrue(testMonitor.isInSilence())
    }

    // MARK: - Edge Cases

    func testZeroTimeout() {
        let noTimeoutMonitor = AudioLevelMonitor(
            voiceThreshold: -40.0,
            voiceDetectionDuration: 0.3,
            inactivityPromptDelay: 30.0,
            inactivityTimeoutDelay: 40.0,
            safetyTimeout: 0 // No timeout
        )

        var timeoutTriggered = false
        noTimeoutMonitor.onSafetyTimeout = {
            timeoutTriggered = true
        }

        noTimeoutMonitor.startMonitoring()

        // Wait and verify timeout never triggers
        let expectation = XCTestExpectation(description: "Wait period")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 2.0)
        XCTAssertFalse(timeoutTriggered)

        noTimeoutMonitor.stopMonitoring()
    }

    func testResetOnRestart() {
        monitor.startMonitoring()
        monitor.updateLevel(-50.0)

        // Stop and restart
        monitor.stopMonitoring()
        monitor.startMonitoring()

        XCTAssertEqual(monitor.silenceDuration, 0)
        XCTAssertEqual(monitor.totalDuration, 0, accuracy: 0.1)
    }
}
