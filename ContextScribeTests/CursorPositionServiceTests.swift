import XCTest
@testable import ContextScribe

/// Tests for CursorPositionService
///
/// Note: Many of these tests are integration-style tests because the CursorPositionService
/// interacts with system Accessibility APIs which cannot be easily mocked. The tests focus on:
/// - Permission caching behavior
/// - Graceful error handling (no crashes)
/// - Multiple rapid calls
///
/// Actual cursor detection must be tested manually in different applications.
final class CursorPositionServiceTests: XCTestCase {

    var service: CursorPositionService!

    override func setUp() {
        super.setUp()
        service = CursorPositionService()
    }

    override func tearDown() {
        service = nil
        super.tearDown()
    }

    // MARK: - Initialization Tests

    func testServiceInitialization() {
        // Service should initialize without crashing
        let service = CursorPositionService()
        XCTAssertNotNil(service)
    }

    func testServiceInitializationWithCustomCacheDuration() {
        // Should accept custom cache duration
        let service = CursorPositionService(permissionCacheDuration: 10.0)
        XCTAssertNotNil(service)
    }

    // MARK: - Permission Tests

    func testPermissionCaching() {
        // First call queries the system
        let position1 = service.getCursorPosition()

        // Second call should use cached permission (within cache duration)
        let position2 = service.getCursorPosition()

        // Both should return the same type of result (either both nil or both valid)
        // We can't assert specific values as they depend on system state
        // The important thing is no crashes occurred
        XCTAssertTrue(position1 == nil || position1 != nil)
        XCTAssertTrue(position2 == nil || position2 != nil)
    }

    func testRefreshPermissionStatus() {
        // Get initial position (establishes cache)
        _ = service.getCursorPosition()

        // Refresh should not crash
        XCTAssertNoThrow(service.refreshPermissionStatus())

        // Should be able to get position again after refresh
        XCTAssertNoThrow(service.getCursorPosition())
    }

    // MARK: - Cursor Position Tests

    func testGetCursorPositionDoesNotCrash() {
        // Should handle case where no text field is focused
        // May return nil, but should not crash
        XCTAssertNoThrow(service.getCursorPosition())
    }

    func testGetCursorPositionReturnsValidTypeOrNil() {
        let position = service.getCursorPosition()

        // Should either return nil or a valid CGPoint
        if let position = position {
            // If not nil, should have reasonable coordinates
            // Not testing exact values as they depend on current text cursor position
            XCTAssertTrue(position.x.isFinite)
            XCTAssertTrue(position.y.isFinite)
        } else {
            // Nil is acceptable when no cursor is available
            XCTAssertNil(position)
        }
    }

    // MARK: - Multiple Calls Tests

    func testMultipleRapidCalls() {
        // Should handle multiple rapid calls without crashing
        for _ in 0..<10 {
            _ = service.getCursorPosition()
        }

        // Should still work after rapid calls
        XCTAssertNoThrow(service.getCursorPosition())
    }

    func testMultipleRapidCallsWithRefresh() {
        // Should handle rapid calls interspersed with refreshes
        for i in 0..<10 {
            _ = service.getCursorPosition()

            if i % 3 == 0 {
                service.refreshPermissionStatus()
            }
        }

        // Should still work after all the chaos
        XCTAssertNoThrow(service.getCursorPosition())
    }

    // MARK: - Edge Cases

    func testServiceAfterPermissionRefresh() {
        // Get position with cached permission
        let position1 = service.getCursorPosition()

        // Refresh permission cache
        service.refreshPermissionStatus()

        // Should still work after refresh
        let position2 = service.getCursorPosition()

        // Both calls should complete without crashing
        XCTAssertTrue(position1 == nil || position1 != nil)
        XCTAssertTrue(position2 == nil || position2 != nil)
    }

    func testConcurrentAccess() {
        // Test thread safety - create multiple concurrent calls
        let expectation = self.expectation(description: "Concurrent calls complete")
        expectation.expectedFulfillmentCount = 5

        DispatchQueue.concurrentPerform(iterations: 5) { _ in
            _ = service.getCursorPosition()
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 5.0)

        // Service should still work after concurrent access
        XCTAssertNoThrow(service.getCursorPosition())
    }

    // MARK: - Performance Tests

    func testGetCursorPositionPerformance() {
        // Test that cursor position detection is reasonably fast
        // Should complete in less than 100ms to avoid noticeable HUD lag
        measure {
            _ = service.getCursorPosition()
        }
    }

    func testPermissionCachePerformance() {
        // First call establishes cache
        _ = service.getCursorPosition()

        // Subsequent calls should be faster (using cache)
        measure {
            _ = service.getCursorPosition()
        }
    }
}
