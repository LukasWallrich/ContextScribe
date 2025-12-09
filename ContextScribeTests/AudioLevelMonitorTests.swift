import XCTest
@testable import ContextScribe

final class AudioLevelMonitorTests: XCTestCase {

    var monitor: AudioLevelMonitor!

    override func setUp() {
        super.setUp()
        monitor = AudioLevelMonitor(
            silenceThreshold: -45.0,
            silenceDurationLimit: 2.0,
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

    // MARK: - Silence Detection Tests

    func testSilenceDetection() {
        let expectation = XCTestExpectation(description: "Silence detected")

        monitor.onSilenceDetected = {
            expectation.fulfill()
        }

        monitor.startMonitoring()
        monitor.updateLevel(-50.0) // Below threshold

        // Wait for silence duration limit (2s) plus buffer
        wait(for: [expectation], timeout: 3.0)
    }

    func testNoSilenceWhenAboveThreshold() {
        var silenceDetected = false

        monitor.onSilenceDetected = {
            silenceDetected = true
        }

        monitor.startMonitoring()
        monitor.updateLevel(-30.0) // Above threshold

        // Wait and verify silence was not detected
        let expectation = XCTestExpectation(description: "Wait period")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 3.0)
        XCTAssertFalse(silenceDetected)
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
        monitor.startMonitoring()
        monitor.updateLevel(-50.0)

        XCTAssertFalse(monitor.isInSilence()) // Not enough time has passed

        // Wait for silence duration
        let expectation = XCTestExpectation(description: "Wait for silence")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 3.0)
        XCTAssertTrue(monitor.isInSilence())
    }

    // MARK: - Edge Cases

    func testZeroTimeout() {
        let noTimeoutMonitor = AudioLevelMonitor(
            silenceThreshold: -45.0,
            silenceDurationLimit: 2.0,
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
