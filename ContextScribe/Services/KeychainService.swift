import Foundation
import Security

/// Service for securely storing and retrieving API keys using the macOS Keychain.
///
/// All keys are stored in a single consolidated keychain item (as a JSON dictionary)
/// so that only one macOS keychain authorization prompt is needed per code-signature change.
public final class KeychainService {

    // MARK: - Errors

    public enum KeychainError: LocalizedError {
        case invalidData
        case unhandledError(status: OSStatus)
        case itemNotFound

        public var errorDescription: String? {
            switch self {
            case .invalidData:
                return "The data stored in the keychain is invalid"
            case .unhandledError(let status):
                return "Keychain error: \(status)"
            case .itemNotFound:
                return "No API key found in keychain"
            }
        }
    }

    // MARK: - Properties

    private let serviceName: String
    private let accountName: String
    /// The account `loadAPIKey()` reads (a provider slot in the app, a custom name in tests).
    public var defaultAccountName: String { accountName }

    /// Account name used for the single consolidated keychain item.
    private static let consolidatedAccount = "api-keys-v2"

    private static let cacheQueue = DispatchQueue(label: "com.contextscribe.keychain.cache", qos: .userInitiated)
    /// In-memory cache of the full key dictionary, keyed by serviceName.
    private static var dictCache: [String: [String: String]] = [:]
    /// Tracks which service names have already attempted legacy migration.
    private static var migrationAttempted: Set<String> = []

    // MARK: - Initialization

    /// Creates a new KeychainService instance
    /// - Parameters:
    ///   - serviceName: The keychain service name (usually bundle ID or app-specific identifier)
    ///   - accountName: The account name for the keychain item
    public init(
        serviceName: String = AppConfig.Security.keychainServiceName,
        accountName: String = AppConfig.Security.keychainAccountName
    ) {
        self.serviceName = serviceName
        self.accountName = accountName
    }

    // MARK: - Public Methods

    /// Saves an API key to the keychain
    public func saveAPIKey(_ apiKey: String) throws {
        try saveAPIKey(apiKey, forAccount: accountName)
    }

    /// Saves an API key to the keychain for a specific account slot.
    public func saveAPIKey(_ apiKey: String, forAccount accountName: String) throws {
        guard apiKey.data(using: .utf8) != nil else {
            throw KeychainError.invalidData
        }

        var dict = (try? loadConsolidatedDict()) ?? [:]
        dict[accountName] = apiKey
        try saveConsolidatedDict(dict)
    }

    /// Loads the API key from the keychain
    public func loadAPIKey() throws -> String? {
        try loadAPIKey(forAccount: accountName)
    }

    /// Loads the API key from a specific account slot in the keychain.
    public func loadAPIKey(forAccount accountName: String) throws -> String? {
        let dict = try loadConsolidatedDict()
        return dict[accountName]
    }

    /// Deletes the API key from the keychain
    public func deleteAPIKey() throws {
        try deleteAPIKey(forAccount: accountName)
    }

    /// Deletes the API key from a specific account slot in the keychain.
    public func deleteAPIKey(forAccount accountName: String) throws {
        var dict = (try? loadConsolidatedDict()) ?? [:]
        dict.removeValue(forKey: accountName)

        if dict.isEmpty {
            try deleteConsolidatedItem()
        } else {
            try saveConsolidatedDict(dict)
        }
    }

    /// Checks if an API key is currently stored in the keychain
    public func hasAPIKey() -> Bool {
        hasAPIKey(forAccount: accountName)
    }

    /// Checks if an API key is currently stored in a specific account slot.
    public func hasAPIKey(forAccount accountName: String) -> Bool {
        guard let dict = try? loadConsolidatedDict() else { return false }
        return dict[accountName] != nil
    }

    /// Updates an existing API key or creates it if it doesn't exist
    public func updateAPIKey(_ apiKey: String) throws {
        try updateAPIKey(apiKey, forAccount: accountName)
    }

    /// Updates an existing API key or creates it if it doesn't exist for a specific account slot.
    public func updateAPIKey(_ apiKey: String, forAccount accountName: String) throws {
        try saveAPIKey(apiKey, forAccount: accountName)
    }

    // MARK: - Consolidated Storage

    /// Loads the full key dictionary from the single consolidated keychain item.
    /// Migrates legacy per-key items on first access.
    private func loadConsolidatedDict() throws -> [String: String] {
        // Return from cache if available
        if let cached = Self.cacheQueue.sync(execute: { Self.dictCache[serviceName] }) {
            return cached
        }

        // Migrate legacy items on first access for this service
        ensureLegacyMigration()

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: Self.consolidatedAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        let dict: [String: String]
        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
                throw KeychainError.invalidData
            }
            dict = decoded

        case errSecItemNotFound:
            dict = [:]

        default:
            throw KeychainError.unhandledError(status: status)
        }

        Self.cacheQueue.sync { Self.dictCache[serviceName] = dict }
        return dict
    }

    /// Saves the full key dictionary as a single consolidated keychain item.
    /// Uses SecItemUpdate when the item already exists to preserve the existing ACL
    /// and avoid re-prompting after rebuilds. Only creates a new item on first use.
    private func saveConsolidatedDict(_ dict: [String: String]) throws {
        let data = try JSONEncoder().encode(dict)

        // Try to update in place first — this preserves the existing ACL,
        // so rebuilds with the same signing identity don't re-prompt.
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: Self.consolidatedAccount
        ]

        let updateAttrs: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttrs as CFDictionary)

        if updateStatus == errSecSuccess {
            Self.cacheQueue.sync { Self.dictCache[serviceName] = dict }
            return
        }

        // Item doesn't exist yet — create it. The first access after a fresh
        // install will prompt; subsequent rebuilds use SecItemUpdate above.
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: Self.consolidatedAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unhandledError(status: addStatus)
        }

        Self.cacheQueue.sync { Self.dictCache[serviceName] = dict }
    }

    /// Deletes the consolidated keychain item entirely.
    private func deleteConsolidatedItem() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: Self.consolidatedAccount
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unhandledError(status: status)
        }

        _ = Self.cacheQueue.sync { Self.dictCache.removeValue(forKey: serviceName) }
    }

    // MARK: - Legacy Migration

    /// One-time migration: reads old per-account keychain items, merges them into the
    /// consolidated item, then deletes the old items.
    private func ensureLegacyMigration() {
        let alreadyDone = Self.cacheQueue.sync { Self.migrationAttempted.contains(serviceName) }
        guard !alreadyDone else { return }
        _ = Self.cacheQueue.sync { Self.migrationAttempted.insert(serviceName) }

        // Check whether the consolidated item already exists (metadata-only, no data read)
        let existsQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: Self.consolidatedAccount,
            kSecReturnData as String: false
        ]
        if SecItemCopyMatching(existsQuery as CFDictionary, nil) == errSecSuccess {
            return // already migrated
        }

        // Try to read old per-account items
        let legacyAccounts = [
            AppConfig.Security.openAIKeychainAccountName,
            AppConfig.Security.geminiKeychainAccountName
        ]

        var migrated: [String: String] = [:]

        for oldAccount in legacyAccounts {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: oldAccount,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]

            var result: AnyObject?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
               let data = result as? Data,
               let key = String(data: data, encoding: .utf8) {
                migrated[oldAccount] = key

                // Delete old item
                let deleteQuery: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: serviceName,
                    kSecAttrAccount as String: oldAccount
                ]
                SecItemDelete(deleteQuery as CFDictionary)
            }
        }

        if !migrated.isEmpty {
            try? saveConsolidatedDict(migrated)
        }
    }
}
