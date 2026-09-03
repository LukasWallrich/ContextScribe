import XCTest
@testable import ContextScribe

final class KeychainServiceTests: XCTestCase {

    var keychainService: KeychainService!
    let testServiceName = "com.contextscribe.test"
    let testAccountName = "test-api-key"

    override func setUp() {
        super.setUp()
        // Use a test-specific service name to avoid conflicts
        keychainService = KeychainService(
            serviceName: testServiceName,
            accountName: testAccountName
        )
        // Clean up any existing test data
        try? keychainService.deleteAPIKey()
    }

    override func tearDown() {
        // Clean up after each test
        try? keychainService.deleteAPIKey()
        keychainService = nil
        super.tearDown()
    }

    // MARK: - Save Tests

    func testSaveAPIKey() throws {
        let testKey = "sk-test-1234567890abcdef"

        XCTAssertNoThrow(try keychainService.saveAPIKey(testKey))

        // Verify it was saved
        let retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, testKey)
    }

    func testSaveEmptyAPIKey() throws {
        let emptyKey = ""

        XCTAssertNoThrow(try keychainService.saveAPIKey(emptyKey))

        let retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, emptyKey)
    }

    func testSaveOverwritesExistingKey() throws {
        let firstKey = "sk-first-key"
        let secondKey = "sk-second-key"

        try keychainService.saveAPIKey(firstKey)
        try keychainService.saveAPIKey(secondKey)

        let retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, secondKey)
    }

    // MARK: - Load Tests

    func testLoadNonExistentAPIKey() throws {
        let retrieved = try keychainService.loadAPIKey()
        XCTAssertNil(retrieved)
    }

    func testLoadAPIKey() throws {
        let testKey = "sk-load-test-key"
        try keychainService.saveAPIKey(testKey)

        let retrieved = try keychainService.loadAPIKey()
        XCTAssertNotNil(retrieved)
        XCTAssertEqual(retrieved, testKey)
    }

    func testLoadPreservesUnicodeCharacters() throws {
        let unicodeKey = "sk-测试-🔑-key"
        try keychainService.saveAPIKey(unicodeKey)

        let retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, unicodeKey)
    }

    // MARK: - Delete Tests

    func testDeleteAPIKey() throws {
        let testKey = "sk-delete-test"
        try keychainService.saveAPIKey(testKey)

        XCTAssertNotNil(try keychainService.loadAPIKey())

        XCTAssertNoThrow(try keychainService.deleteAPIKey())

        let retrieved = try keychainService.loadAPIKey()
        XCTAssertNil(retrieved)
    }

    func testDeleteNonExistentKey() {
        // Should not throw when deleting a non-existent key
        XCTAssertNoThrow(try keychainService.deleteAPIKey())
    }

    func testDeleteMultipleTimes() throws {
        let testKey = "sk-multi-delete"
        try keychainService.saveAPIKey(testKey)

        XCTAssertNoThrow(try keychainService.deleteAPIKey())
        XCTAssertNoThrow(try keychainService.deleteAPIKey())
        XCTAssertNoThrow(try keychainService.deleteAPIKey())
    }

    // MARK: - Has API Key Tests

    func testHasAPIKeyWhenExists() throws {
        XCTAssertFalse(keychainService.hasAPIKey())

        try keychainService.saveAPIKey("sk-test-key")

        XCTAssertTrue(keychainService.hasAPIKey())
    }

    func testHasAPIKeyWhenNotExists() {
        XCTAssertFalse(keychainService.hasAPIKey())
    }

    func testHasAPIKeyAfterDelete() throws {
        try keychainService.saveAPIKey("sk-test-key")
        XCTAssertTrue(keychainService.hasAPIKey())

        try keychainService.deleteAPIKey()
        XCTAssertFalse(keychainService.hasAPIKey())
    }

    // MARK: - Update Tests

    func testUpdateExistingKey() throws {
        let originalKey = "sk-original-key"
        let updatedKey = "sk-updated-key"

        try keychainService.saveAPIKey(originalKey)

        XCTAssertNoThrow(try keychainService.updateAPIKey(updatedKey))

        let retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, updatedKey)
    }

    func testUpdateNonExistentKey() throws {
        let newKey = "sk-new-key"

        // Update should create the key if it doesn't exist
        XCTAssertNoThrow(try keychainService.updateAPIKey(newKey))

        let retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, newKey)
    }

    func testUpdateEmptyToNonEmpty() throws {
        try keychainService.saveAPIKey("")
        try keychainService.updateAPIKey("sk-new-key")

        let retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, "sk-new-key")
    }

    // MARK: - Service Isolation Tests

    func testSeparateAccountSlotsDoNotOverwriteEachOther() throws {
        let openAIAccount = "test-openai-slot"
        let geminiAccount = "test-gemini-slot"
        let openAIKey = "sk-openai-slot-key"
        let geminiKey = "AIza-test-gemini-slot-key"

        defer {
            try? keychainService.deleteAPIKey(forAccount: openAIAccount)
            try? keychainService.deleteAPIKey(forAccount: geminiAccount)
        }

        try keychainService.updateAPIKey(openAIKey, forAccount: openAIAccount)
        try keychainService.updateAPIKey(geminiKey, forAccount: geminiAccount)

        XCTAssertEqual(try keychainService.loadAPIKey(forAccount: openAIAccount), openAIKey)
        XCTAssertEqual(try keychainService.loadAPIKey(forAccount: geminiAccount), geminiKey)
        XCTAssertTrue(keychainService.hasAPIKey(forAccount: openAIAccount))
        XCTAssertTrue(keychainService.hasAPIKey(forAccount: geminiAccount))
    }

    func testMultipleServiceInstances() throws {
        let service1 = KeychainService(
            serviceName: "com.test.service1",
            accountName: "account1"
        )
        let service2 = KeychainService(
            serviceName: "com.test.service2",
            accountName: "account2"
        )

        defer {
            try? service1.deleteAPIKey()
            try? service2.deleteAPIKey()
        }

        let key1 = "sk-service1-key"
        let key2 = "sk-service2-key"

        try service1.saveAPIKey(key1)
        try service2.saveAPIKey(key2)

        XCTAssertEqual(try service1.loadAPIKey(), key1)
        XCTAssertEqual(try service2.loadAPIKey(), key2)

        try service1.deleteAPIKey()

        XCTAssertNil(try service1.loadAPIKey())
        XCTAssertEqual(try service2.loadAPIKey(), key2)
    }

    // MARK: - Long String Tests

    func testSaveLongAPIKey() throws {
        // Some API keys can be quite long
        let longKey = "sk-proj-" + String(repeating: "a", count: 500)

        try keychainService.saveAPIKey(longKey)

        let retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, longKey)
    }

    // MARK: - Default Initialization Tests

    func testDefaultInitialization() {
        // Test that default initialization works and uses AppConfig values
        // We don't perform actual keychain operations with production service name
        // to avoid conflicts with existing data or permission issues in test environments
        let defaultService = KeychainService()

        // Verify the service was created (can't access private properties to verify config values)
        XCTAssertNotNil(defaultService)

        // Test that hasAPIKey doesn't crash (read-only operation is safe)
        _ = defaultService.hasAPIKey()
    }

    // MARK: - Integration Test

    func testFullLifecycle() throws {
        // Complete lifecycle: save -> load -> update -> load -> delete -> load
        let key1 = "sk-lifecycle-1"
        let key2 = "sk-lifecycle-2"

        // Save
        try keychainService.saveAPIKey(key1)
        XCTAssertTrue(keychainService.hasAPIKey())

        // Load
        var retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, key1)

        // Update
        try keychainService.updateAPIKey(key2)
        retrieved = try keychainService.loadAPIKey()
        XCTAssertEqual(retrieved, key2)

        // Delete
        try keychainService.deleteAPIKey()
        XCTAssertFalse(keychainService.hasAPIKey())

        // Load after delete
        retrieved = try keychainService.loadAPIKey()
        XCTAssertNil(retrieved)
    }
}
