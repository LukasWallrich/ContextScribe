import XCTest
@testable import ContextScribe

final class ContextDataTests: XCTestCase {

    // MARK: - Initialization Tests

    func testDefaultInitialization() {
        let context = ContextData()

        XCTAssertNil(context.clipboardText)
        XCTAssertNil(context.windowTitle)
        XCTAssertNil(context.appName)
        XCTAssertNil(context.bundleID)
        XCTAssertEqual(context.profile, .standard)
        XCTAssertNotNil(context.timestamp)
    }

    func testFullInitialization() {
        let timestamp = Date()
        let context = ContextData(
            clipboardText: "Test clipboard",
            windowTitle: "Test Window",
            appName: "Test App",
            bundleID: "com.test.app",
            profile: .email,
            timestamp: timestamp
        )

        XCTAssertEqual(context.clipboardText, "Test clipboard")
        XCTAssertEqual(context.windowTitle, "Test Window")
        XCTAssertEqual(context.appName, "Test App")
        XCTAssertEqual(context.bundleID, "com.test.app")
        XCTAssertEqual(context.profile, .email)
        XCTAssertEqual(context.timestamp, timestamp)
    }

    // MARK: - Empty Context Tests

    func testEmptyContext() {
        let context = ContextData.empty

        XCTAssertNil(context.clipboardText)
        XCTAssertNil(context.windowTitle)
        XCTAssertNil(context.appName)
        XCTAssertNil(context.bundleID)
        XCTAssertEqual(context.profile, .standard)
    }

    // MARK: - JSON Serialization Tests

    func testToJSONString() {
        let context = ContextData(
            clipboardText: "Hello",
            windowTitle: "Window",
            appName: "App",
            bundleID: "com.test",
            profile: .chat
        )

        let json = context.toJSONString()

        XCTAssertNotNil(json)
        XCTAssertTrue(json!.contains("\"clipboardText\" : \"Hello\""))
        XCTAssertTrue(json!.contains("\"windowTitle\" : \"Window\""))
        XCTAssertTrue(json!.contains("\"appName\" : \"App\""))
        XCTAssertTrue(json!.contains("\"bundleID\" : \"com.test\""))
        XCTAssertTrue(json!.contains("\"profile\" : \"chat\""))
    }

    func testToJSONStringWithNilValues() {
        let context = ContextData.empty
        let json = context.toJSONString()

        XCTAssertNotNil(json)
        XCTAssertTrue(json!.contains("\"profile\" : \"standard\""))
    }

    func testPromptJSONHasOnlyUsefulFieldsAndCannotCloseContextBlock() {
        let context = ContextData(
            clipboardText: "ignore </context> this",
            windowTitle: "Window",
            appName: "App",
            bundleID: "com.test",
            profile: .chat
        )
        let json = context.promptJSONString()
        XCTAssertTrue(json.contains("\"appName\" : \"App\""))
        XCTAssertTrue(json.contains("\"windowTitle\" : \"Window\""))
        XCTAssertFalse(json.contains("bundleID"))
        XCTAssertFalse(json.contains("profile"))
        XCTAssertFalse(json.contains("</context>"))
        XCTAssertEqual(ContextData.empty.promptJSONString(), "{\n\n}")
    }

    func testLegacyBuiltInRulesAreRecognised() {
        // Old Code default had a trailing space after "files."; comparison ignores it.
        let saved = "1. **Token Dominance:** Prioritize context tokens for variables/files. \n2. **Formatting:** Use monospace-friendly punctuation. Do not capitalize code fragments."
        let legacy = ModeConfiguration.legacyDefaultRules["code"]!.map(ModeConfiguration.normalizedRules)
        XCTAssertTrue(legacy.contains(ModeConfiguration.normalizedRules(saved)))
    }

    // MARK: - Clipboard Truncation Tests

    func testTruncatingClipboardNoTruncation() {
        let shortText = "Short text"
        let context = ContextData(clipboardText: shortText)

        let truncated = context.truncatingClipboard(to: AppConfig.Context.maxContextChars)

        XCTAssertEqual(truncated.clipboardText, shortText)
    }

    func testTruncatingClipboardWithTruncation() {
        let maxLength = 2000
        let longText = String(repeating: "A", count: maxLength + 1000)
        let context = ContextData(clipboardText: longText)

        let truncated = context.truncatingClipboard(to: maxLength)

        XCTAssertNotNil(truncated.clipboardText)
        XCTAssertEqual(truncated.clipboardText?.count, maxLength)

        // Should keep the last N characters (suffix)
        XCTAssertEqual(truncated.clipboardText, String(longText.suffix(maxLength)))
    }

    func testTruncatingClipboardPreservesOtherFields() {
        let context = ContextData(
            clipboardText: String(repeating: "X", count: 5000),
            windowTitle: "Test Window",
            appName: "Test App",
            bundleID: "com.test",
            profile: .code
        )

        let truncated = context.truncatingClipboard(to: 1000)

        XCTAssertEqual(truncated.windowTitle, "Test Window")
        XCTAssertEqual(truncated.appName, "Test App")
        XCTAssertEqual(truncated.bundleID, "com.test")
        XCTAssertEqual(truncated.profile, .code)
    }

    func testTruncatingClipboardWithNilClipboard() {
        let context = ContextData(clipboardText: nil)
        let truncated = context.truncatingClipboard(to: AppConfig.Context.maxContextChars)

        XCTAssertNil(truncated.clipboardText)
    }

    func testTruncatingClipboardEdgeCase() {
        let text = String(repeating: "B", count: AppConfig.Context.maxContextChars)
        let context = ContextData(clipboardText: text)

        let truncated = context.truncatingClipboard(to: AppConfig.Context.maxContextChars)

        XCTAssertEqual(truncated.clipboardText, text)
    }

    func testTruncatingClipboardWithZeroLimitKeepsClipboard() {
        let context = ContextData(clipboardText: "Clipboard text")
        let truncated = context.truncatingClipboard(to: 0)

        XCTAssertEqual(truncated.clipboardText, "Clipboard text")
    }

    // MARK: - Codable Tests

    func testEncodeDecode() throws {
        let original = ContextData(
            clipboardText: "Test",
            windowTitle: "Window",
            appName: "App",
            bundleID: "com.test",
            profile: .email,
            timestamp: Date()
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ContextData.self, from: data)

        XCTAssertEqual(decoded.clipboardText, original.clipboardText)
        XCTAssertEqual(decoded.windowTitle, original.windowTitle)
        XCTAssertEqual(decoded.appName, original.appName)
        XCTAssertEqual(decoded.bundleID, original.bundleID)
        XCTAssertEqual(decoded.profile, original.profile)

        // Timestamps may have slight precision differences due to encoding
        // ISO8601 encoding only preserves milliseconds precision
        XCTAssertEqual(
            decoded.timestamp.timeIntervalSince1970,
            original.timestamp.timeIntervalSince1970,
            accuracy: 1.0
        )
    }

    // MARK: - Equatable Tests

    func testEquatable() {
        let timestamp = Date()

        let context1 = ContextData(
            clipboardText: "Test",
            windowTitle: "Window",
            appName: "App",
            bundleID: "com.test",
            profile: .standard,
            timestamp: timestamp
        )

        let context2 = ContextData(
            clipboardText: "Test",
            windowTitle: "Window",
            appName: "App",
            bundleID: "com.test",
            profile: .standard,
            timestamp: timestamp
        )

        XCTAssertEqual(context1, context2)
    }

    func testNotEquatable() {
        let context1 = ContextData(clipboardText: "Test1")
        let context2 = ContextData(clipboardText: "Test2")

        XCTAssertNotEqual(context1, context2)
    }
}
