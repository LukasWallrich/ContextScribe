import XCTest
@testable import ContextScribe

final class DictationProfileTests: XCTestCase {

    // MARK: - Display Name Tests

    func testDisplayNames() {
        XCTAssertEqual(DictationProfile.standard.displayName, "Standard")
        XCTAssertEqual(DictationProfile.email.displayName, "Email")
        XCTAssertEqual(DictationProfile.code.displayName, "Code")
        XCTAssertEqual(DictationProfile.chat.displayName, "Chat")
    }

    // MARK: - Description Tests

    func testDescriptions() {
        XCTAssertFalse(DictationProfile.standard.description.isEmpty)
        XCTAssertFalse(DictationProfile.email.description.isEmpty)
        XCTAssertFalse(DictationProfile.code.description.isEmpty)
        XCTAssertFalse(DictationProfile.chat.description.isEmpty)
    }

    // MARK: - Profile Detection Tests

    func testDetectEmailProfile() {
        XCTAssertEqual(DictationProfile.detect(from: "com.apple.mail"), .email)
        XCTAssertEqual(DictationProfile.detect(from: "com.microsoft.Outlook"), .email)
        XCTAssertEqual(DictationProfile.detect(from: "com.superhuman.Superhuman"), .email)
    }

    func testDetectCodeProfile() {
        XCTAssertEqual(DictationProfile.detect(from: "com.microsoft.VSCode"), .code)
        XCTAssertEqual(DictationProfile.detect(from: "com.apple.dt.Xcode"), .code)
        XCTAssertEqual(DictationProfile.detect(from: "com.googlecode.iterm2"), .code)
        XCTAssertEqual(DictationProfile.detect(from: "com.jetbrains.intellij"), .code)
    }

    func testDetectChatProfile() {
        XCTAssertEqual(DictationProfile.detect(from: "com.tinyspeck.slackmacgap"), .chat)
        XCTAssertEqual(DictationProfile.detect(from: "com.hnc.Discord"), .chat)
        XCTAssertEqual(DictationProfile.detect(from: "com.apple.MobileSMS"), .chat)
        XCTAssertEqual(DictationProfile.detect(from: "us.zoom.xos"), .chat)
    }

    func testDetectUnknownBundleID() {
        XCTAssertEqual(DictationProfile.detect(from: "com.unknown.app"), .standard)
        XCTAssertEqual(DictationProfile.detect(from: ""), .standard)
        XCTAssertEqual(DictationProfile.detect(from: "invalid-bundle-id"), .standard)
    }

    // MARK: - Bundle ID Mapping Tests

    func testBundleIDMappingNotEmpty() {
        XCTAssertFalse(DictationProfile.bundleIDMapping.isEmpty)
        XCTAssertGreaterThan(DictationProfile.bundleIDMapping.count, 10)
    }

    func testBundleIDMappingContainsAllProfiles() {
        let mappedProfiles = Set(DictationProfile.bundleIDMapping.values)

        // Standard is the fallback, so it's OK if it's not in the mapping
        XCTAssertTrue(mappedProfiles.contains(.email))
        XCTAssertTrue(mappedProfiles.contains(.code))
        XCTAssertTrue(mappedProfiles.contains(.chat))
    }

    func testBundleIDsAreValid() {
        for bundleID in DictationProfile.bundleIDMapping.keys {
            // Bundle IDs should generally contain dots or be known exceptions
            XCTAssertTrue(
                bundleID.contains(".") || bundleID == "WhatsApp",
                "Bundle ID '\(bundleID)' doesn't follow expected format"
            )
        }
    }

    // MARK: - Codable Tests

    func testEncodeDecode() throws {
        let profiles: [DictationProfile] = [.standard, .email, .code, .chat]

        for profile in profiles {
            let encoder = JSONEncoder()
            let data = try encoder.encode(profile)

            let decoder = JSONDecoder()
            let decoded = try decoder.decode(DictationProfile.self, from: data)

            XCTAssertEqual(profile, decoded)
        }
    }

    func testRawValue() {
        XCTAssertEqual(DictationProfile.standard.rawValue, "standard")
        XCTAssertEqual(DictationProfile.email.rawValue, "email")
        XCTAssertEqual(DictationProfile.code.rawValue, "code")
        XCTAssertEqual(DictationProfile.chat.rawValue, "chat")
    }

    func testInitFromRawValue() {
        XCTAssertEqual(DictationProfile(rawValue: "standard"), .standard)
        XCTAssertEqual(DictationProfile(rawValue: "email"), .email)
        XCTAssertEqual(DictationProfile(rawValue: "code"), .code)
        XCTAssertEqual(DictationProfile(rawValue: "chat"), .chat)
        XCTAssertNil(DictationProfile(rawValue: "invalid"))
    }

    // MARK: - CaseIterable Tests

    func testAllCases() {
        let allCases = DictationProfile.allCases

        XCTAssertEqual(allCases.count, 4)
        XCTAssertTrue(allCases.contains(.standard))
        XCTAssertTrue(allCases.contains(.email))
        XCTAssertTrue(allCases.contains(.code))
        XCTAssertTrue(allCases.contains(.chat))
    }
}
