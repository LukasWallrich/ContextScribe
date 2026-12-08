import XCTest
import AppKit
@testable import ContextScribe

final class InjectionServiceTests: XCTestCase {

    var service: InjectionService!
    var originalClipboard: String?

    override func setUp() {
        super.setUp()
        service = InjectionService(pasteDelay: 1000, dryRun: true) // 1ms for faster tests, no actual Cmd+V

        // Back up the current clipboard
        originalClipboard = NSPasteboard.general.string(forType: .string)
    }

    override func tearDown() {
        // Restore the original clipboard
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let original = originalClipboard {
            pasteboard.setString(original, forType: .string)
        }

        service = nil
        originalClipboard = nil
        super.tearDown()
    }

    // MARK: - Helper Methods

    /// Waits for the clipboard to be restored after injection
    private func waitForClipboardRestore() {
        let expectation = XCTestExpectation(description: "Wait for clipboard restore")
        // Wait slightly longer than pasteDelay + 100ms (the restore delay in InjectionService)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 1.0)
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
            profile: .standard
        )

        XCTAssertTrue(service.canInject(text: "Hello World", context: context))
    }

    func testCannotInjectEmptyText() {
        let context = ContextData(
            clipboardText: nil,
            windowTitle: nil,
            appName: nil,
            bundleID: nil,
            profile: .standard
        )

        XCTAssertFalse(service.canInject(text: "", context: context))
    }

    // MARK: - Injection Tests

    func testInjectTextSuccess() throws {
        let context = ContextData(
            clipboardText: "original clipboard",
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .standard
        )

        let textToInject = "Injected text"

        // This will actually modify the clipboard temporarily
        // We can't fully test the paste simulation, but we can test the flow
        XCTAssertNoThrow(try service.injectText(textToInject, context: context))

        // Wait for clipboard restoration
        waitForClipboardRestore()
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
            profile: .standard
        )

        let longText = String(repeating: "Lorem ipsum dolor sit amet. ", count: 100)

        XCTAssertNoThrow(try service.injectText(longText, context: context))
        waitForClipboardRestore()
    }

    func testInjectUnicodeText() {
        let context = ContextData(
            clipboardText: nil,
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .standard
        )

        let unicodeText = "Hello 世界 🌍 Привет"

        XCTAssertNoThrow(try service.injectText(unicodeText, context: context))
        waitForClipboardRestore()
    }

    func testInjectSpecialCharacters() {
        let context = ContextData(
            clipboardText: nil,
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .code
        )

        let codeText = "let x = \"test\"; // Comment\nreturn x;"

        XCTAssertNoThrow(try service.injectText(codeText, context: context))
        waitForClipboardRestore()
    }

    // MARK: - Clipboard Preservation Tests

    func testInjectPreservesNonTextClipboardContent() throws {
        let pasteboard = NSPasteboard.general

        // Put a non-plain-text representation on the clipboard (e.g. an image / custom type).
        let customType = NSPasteboard.PasteboardType("com.contextscribe.test.binary")
        let payload = Data([0x00, 0x01, 0x02, 0xFF, 0xFE])
        let item = NSPasteboardItem()
        item.setData(payload, forType: customType)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let context = ContextData(
            clipboardText: nil,
            windowTitle: "Test",
            appName: "Test",
            bundleID: "com.test",
            profile: .standard
        )

        XCTAssertNoThrow(try service.injectText("Injected text", context: context))
        waitForClipboardRestore()

        // The original non-text content must survive the paste/restore cycle.
        XCTAssertEqual(pasteboard.data(forType: customType), payload,
                       "Non-text clipboard content should be preserved across injection")
    }

    func testSnapshotAndRestoreRoundTripsMultipleTypes() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.contextscribe.test.roundtrip"))
        defer { pasteboard.releaseGlobally() }

        let item = NSPasteboardItem()
        item.setString("plain", forType: .string)
        item.setData(Data([0xDE, 0xAD, 0xBE, 0xEF]),
                     forType: NSPasteboard.PasteboardType("com.contextscribe.test.blob"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let snapshot = InjectionService.snapshotPasteboard(pasteboard)

        // Clobber the pasteboard, then restore from the snapshot.
        pasteboard.clearContents()
        pasteboard.setString("overwritten", forType: .string)

        InjectionService.restorePasteboard(pasteboard, from: snapshot)

        XCTAssertEqual(pasteboard.string(forType: .string), "plain")
        XCTAssertEqual(
            pasteboard.data(forType: NSPasteboard.PasteboardType("com.contextscribe.test.blob")),
            Data([0xDE, 0xAD, 0xBE, 0xEF])
        )
    }

    func testRestoreKeepsANewerCopy() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.contextscribe.test.newer-copy"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("original", forType: .string)
        let snapshot = InjectionService.snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("dictated text", forType: .string)
        let injected = pasteboard.changeCount

        // The user copies something before the delayed restore runs.
        pasteboard.clearContents()
        pasteboard.setString("copied meanwhile", forType: .string)
        InjectionService.restorePasteboard(pasteboard, from: snapshot, ifChangeCountIs: injected)
        XCTAssertEqual(pasteboard.string(forType: .string), "copied meanwhile")

        // Without a newer copy, the original comes back.
        let current = pasteboard.changeCount
        InjectionService.restorePasteboard(pasteboard, from: snapshot, ifChangeCountIs: current)
        XCTAssertEqual(pasteboard.string(forType: .string), "original")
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
                profile: profile
            )

            XCTAssertNoThrow(try service.injectText("Test text", context: context))
            waitForClipboardRestore()
        }
    }
}
