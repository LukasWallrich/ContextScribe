import XCTest
@testable import ContextScribe

final class InjectionServiceTests: XCTestCase {

    var service: InjectionService!

    override func setUp() {
        super.setUp()
        service = InjectionService(pasteDelay: 1000) // 1ms for faster tests
    }

    override func tearDown() {
        service = nil
        super.tearDown()
    }

    // MARK: - Initialization Tests

    func testInitialization() {
        XCTAssertNotNil(service)
    }

    func testDefaultInitialization() {
        let defaultService = InjectionService()
        XCTAssertNotNil(defaultService)
    }

    // MARK: - Validation Tests

    func testCanInjectNormalText() {
        let context = ContextData(
            clipboardText: "test",
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .standard,
            isSecureField: false
        )

        XCTAssertTrue(service.canInject(text: "Hello World", context: context))
    }

    func testCannotInjectEmptyText() {
        let context = ContextData(
            clipboardText: nil,
            windowTitle: nil,
            appName: nil,
            bundleID: nil,
            profile: .standard,
            isSecureField: false
        )

        XCTAssertFalse(service.canInject(text: "", context: context))
    }

    func testCannotInjectIntoSecureField() {
        let secureContext = ContextData(
            clipboardText: nil,
            windowTitle: "Login",
            appName: "App",
            bundleID: "com.app",
            profile: .standard,
            isSecureField: true
        )

        XCTAssertFalse(service.canInject(text: "password123", context: secureContext))
    }

    // MARK: - Injection Tests

    func testInjectTextBlockedBySecureField() {
        let secureContext = ContextData(
            clipboardText: nil,
            windowTitle: "Login",
            appName: "App",
            bundleID: "com.app",
            profile: .standard,
            isSecureField: true
        )

        XCTAssertThrowsError(try service.injectText("test", context: secureContext)) { error in
            XCTAssertTrue(error is InjectionService.InjectionError)
            if let injectionError = error as? InjectionService.InjectionError,
               case .secureFieldBlocked = injectionError {
                // Expected error
            } else {
                XCTFail("Wrong error type")
            }
        }
    }

    func testInjectTextSuccess() throws {
        let context = ContextData(
            clipboardText: "original clipboard",
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .standard,
            isSecureField: false
        )

        let textToInject = "Injected text"

        // This will actually modify the clipboard temporarily
        // We can't fully test the paste simulation, but we can test the flow
        XCTAssertNoThrow(try service.injectText(textToInject, context: context))

        // Give time for clipboard restoration
        let expectation = XCTestExpectation(description: "Wait for clipboard restore")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 1.0)
    }

    // MARK: - Notification Tests

    func testShowBlockedNotification() {
        // Should not crash when called
        XCTAssertNoThrow(service.showBlockedNotification(reason: "Test reason"))
    }

    // MARK: - Edge Cases

    func testInjectLongText() {
        let context = ContextData(
            clipboardText: nil,
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .standard,
            isSecureField: false
        )

        let longText = String(repeating: "Lorem ipsum dolor sit amet. ", count: 100)

        XCTAssertNoThrow(try service.injectText(longText, context: context))
    }

    func testInjectUnicodeText() {
        let context = ContextData(
            clipboardText: nil,
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .standard,
            isSecureField: false
        )

        let unicodeText = "Hello 世界 🌍 Привет"

        XCTAssertNoThrow(try service.injectText(unicodeText, context: context))
    }

    func testInjectSpecialCharacters() {
        let context = ContextData(
            clipboardText: nil,
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .code,
            isSecureField: false
        )

        let codeText = "let x = \"test\"; // Comment\nreturn x;"

        XCTAssertNoThrow(try service.injectText(codeText, context: context))
    }

    // MARK: - Context Profile Tests

    func testInjectWithDifferentProfiles() {
        let profiles: [DictationProfile] = [.standard, .email, .code, .chat]

        for profile in profiles {
            let context = ContextData(
                clipboardText: nil,
                windowTitle: "Test",
                appName: "Test",
                bundleID: "com.test",
                profile: profile,
                isSecureField: false
            )

            XCTAssertNoThrow(try service.injectText("Test text", context: context))
        }
    }
}
