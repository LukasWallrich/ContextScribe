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
        XCTAssertFalse(context.isSecureField)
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
            isSecureField: true,
            timestamp: timestamp
        )

        XCTAssertEqual(context.clipboardText, "Test clipboard")
        XCTAssertEqual(context.windowTitle, "Test Window")
        XCTAssertEqual(context.appName, "Test App")
        XCTAssertEqual(context.bundleID, "com.test.app")
        XCTAssertEqual(context.profile, .email)
        XCTAssertTrue(context.isSecureField)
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
        XCTAssertFalse(context.isSecureField)
    }

    // MARK: - JSON Serialization Tests

    func testToJSONString() {
        let context = ContextData(
            clipboardText: "Hello",
            windowTitle: "Window",
            appName: "App",
            bundleID: "com.test",
            profile: .chat,
            isSecureField: false
        )

        let json = context.toJSONString()

        XCTAssertNotNil(json)
        XCTAssertTrue(json!.contains("\"clipboardText\" : \"Hello\""))
        XCTAssertTrue(json!.contains("\"windowTitle\" : \"Window\""))
        XCTAssertTrue(json!.contains("\"appName\" : \"App\""))
        XCTAssertTrue(json!.contains("\"bundleID\" : \"com.test\""))
        XCTAssertTrue(json!.contains("\"profile\" : \"chat\""))
        XCTAssertTrue(json!.contains("\"isSecureField\" : false"))
    }

    func testToJSONStringWithNilValues() {
        let context = ContextData.empty
        let json = context.toJSONString()

        XCTAssertNotNil(json)
        XCTAssertTrue(json!.contains("\"profile\" : \"standard\""))
        XCTAssertTrue(json!.contains("\"isSecureField\" : false"))
    }

    // MARK: - Clipboard Truncation Tests

    func testTruncatingClipboardNoTruncation() {
        let shortText = "Short text"
        let context = ContextData(clipboardText: shortText)

        let truncated = context.truncatingClipboard(to: 2000)

        XCTAssertEqual(truncated.clipboardText, shortText)
    }

    func testTruncatingClipboardWithTruncation() {
        let longText = String(repeating: "A", count: 3000)
        let context = ContextData(clipboardText: longText)

        let truncated = context.truncatingClipboard(to: 2000)

        XCTAssertNotNil(truncated.clipboardText)
        XCTAssertEqual(truncated.clipboardText?.count, 2000)

        // Should keep the last 2000 characters (suffix)
        XCTAssertEqual(truncated.clipboardText, String(longText.suffix(2000)))
    }

    func testTruncatingClipboardPreservesOtherFields() {
        let context = ContextData(
            clipboardText: String(repeating: "X", count: 5000),
            windowTitle: "Test Window",
            appName: "Test App",
            bundleID: "com.test",
            profile: .code,
            isSecureField: true
        )

        let truncated = context.truncatingClipboard(to: 1000)

        XCTAssertEqual(truncated.windowTitle, "Test Window")
        XCTAssertEqual(truncated.appName, "Test App")
        XCTAssertEqual(truncated.bundleID, "com.test")
        XCTAssertEqual(truncated.profile, .code)
        XCTAssertTrue(truncated.isSecureField)
    }

    func testTruncatingClipboardWithNilClipboard() {
        let context = ContextData(clipboardText: nil)
        let truncated = context.truncatingClipboard(to: 2000)

        XCTAssertNil(truncated.clipboardText)
    }

    func testTruncatingClipboardEdgeCase() {
        let text = String(repeating: "B", count: 2000)
        let context = ContextData(clipboardText: text)

        let truncated = context.truncatingClipboard(to: 2000)

        XCTAssertEqual(truncated.clipboardText, text)
    }

    // MARK: - Codable Tests

    func testEncodeDecode() throws {
        let original = ContextData(
            clipboardText: "Test",
            windowTitle: "Window",
            appName: "App",
            bundleID: "com.test",
            profile: .email,
            isSecureField: true,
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
        XCTAssertEqual(decoded.isSecureField, original.isSecureField)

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
            isSecureField: false,
            timestamp: timestamp
        )

        let context2 = ContextData(
            clipboardText: "Test",
            windowTitle: "Window",
            appName: "App",
            bundleID: "com.test",
            profile: .standard,
            isSecureField: false,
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
