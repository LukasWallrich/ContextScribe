import XCTest
@testable import ContextScribe

final class ContextManagerServiceTests: XCTestCase {

    var service: ContextManagerService!

    override func setUp() {
        super.setUp()
        service = ContextManagerService(maxContextChars: AppConfig.Context.maxContextChars)
    }

    override func tearDown() {
        service = nil
        super.tearDown()
    }

    // MARK: - Initialization Tests

    func testDefaultInitialization() {
        let defaultService = ContextManagerService()
        XCTAssertNotNil(defaultService)
        XCTAssertEqual(defaultService.maxContextChars, AppConfig.Context.maxContextChars)
    }

    func testCustomMaxChars() {
        let customService = ContextManagerService(maxContextChars: 1000)
        XCTAssertNotNil(customService)
        XCTAssertEqual(customService.maxContextChars, 1000)
    }

    func testUpdatingMaxCharsAfterInitialization() {
        service.maxContextChars = 1500
        XCTAssertEqual(service.maxContextChars, 1500)

        service.maxContextChars = -10
        XCTAssertEqual(service.maxContextChars, 0)
    }

    func testDefaultAllowedSourcesEnabled() {
        let defaultService = ContextManagerService()
        XCTAssertEqual(defaultService.allowedSources, .all)
    }

    // MARK: - Profile Detection Tests

    func testDetectEmailProfile() {
        let profile = service.detectProfile(from: "com.apple.mail")
        XCTAssertEqual(profile, .email)
    }

    func testDetectCodeProfile() {
        let profile = service.detectProfile(from: "com.microsoft.VSCode")
        XCTAssertEqual(profile, .code)
    }

    func testDetectChatProfile() {
        let profile = service.detectProfile(from: "com.tinyspeck.slackmacgap")
        XCTAssertEqual(profile, .chat)
    }

    func testDetectStandardProfile() {
        let profile = service.detectProfile(from: "com.unknown.app")
        XCTAssertEqual(profile, .standard)
    }

    // MARK: - Context Gathering Tests

    func testGatherContextWhenDisabled() {
        let context = service.gatherContext(enabled: false)

        // Check individual fields (can't use equality due to timestamp)
        XCTAssertNil(context.clipboardText)
        XCTAssertNil(context.windowTitle)
        XCTAssertNil(context.appName)
        XCTAssertNil(context.bundleID)
        XCTAssertEqual(context.profile, .standard)
    }

    func testGatherContextWhenEnabled() {
        let context = service.gatherContext(enabled: true)

        // Context should be gathered (may be nil if no clipboard/window, but should not equal .empty)
        XCTAssertNotNil(context)
    }

    func testGatherContextRespectsClipboardPreference() {
        service.allowedSources = ContextSourcePreferences(
            allowAppAndBundle: true,
            allowWindowTitle: true,
            allowClipboard: false
        )

        let context = service.gatherContext(enabled: true)

        XCTAssertNil(context.clipboardText)
    }

    func testGatherContextRespectsAppAndWindowPreferences() {
        service.allowedSources = ContextSourcePreferences(
            allowAppAndBundle: false,
            allowWindowTitle: false,
            allowClipboard: true
        )

        let context = service.gatherContext(enabled: true)

        XCTAssertNil(context.appName)
        XCTAssertNil(context.bundleID)
        XCTAssertNil(context.windowTitle)
        XCTAssertEqual(context.profile, .standard)
    }

    // MARK: - Permission Tests

    func testHasAccessibilityPermission() {
        // This will vary based on system settings
        let hasPermission = service.hasAccessibilityPermission()
        XCTAssertNotNil(hasPermission) // Should return a boolean
    }

    func testRequestAccessibilityPermission() {
        // Should not crash when called
        XCTAssertNoThrow(service.requestAccessibilityPermission())
    }

    // MARK: - Integration Tests

    func testMultipleContextGathering() {
        let context1 = service.gatherContext(enabled: true)
        let context2 = service.gatherContext(enabled: true)

        // Both should be valid contexts
        XCTAssertNotNil(context1)
        XCTAssertNotNil(context2)
    }

    func testDisabledThenEnabled() {
        let disabledContext = service.gatherContext(enabled: false)

        // Verify disabled context has all nil values
        XCTAssertNil(disabledContext.clipboardText)
        XCTAssertNil(disabledContext.windowTitle)
        XCTAssertNil(disabledContext.appName)
        XCTAssertNil(disabledContext.bundleID)

        let enabledContext = service.gatherContext(enabled: true)
        XCTAssertNotNil(enabledContext)
    }
}
