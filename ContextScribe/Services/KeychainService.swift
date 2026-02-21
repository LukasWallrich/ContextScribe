import Foundation
import Security

/// Service for securely storing and retrieving API keys using the macOS Keychain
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
    private static let cacheQueue = DispatchQueue(label: "com.contextscribe.keychain.cache", qos: .userInitiated)
    private static var apiKeyCache: [String: String] = [:]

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
    /// - Parameter apiKey: The API key string to store
    /// - Throws: KeychainError if the save operation fails
    public func saveAPIKey(_ apiKey: String) throws {
        try saveAPIKey(apiKey, forAccount: accountName)
    }

    /// Saves an API key to the keychain for a specific account slot.
    /// - Parameters:
    ///   - apiKey: The API key string to store
    ///   - accountName: The account name slot for the key
    public func saveAPIKey(_ apiKey: String, forAccount accountName: String) throws {
        guard let data = apiKey.data(using: .utf8) else {
            throw KeychainError.invalidData
        }

        // First, try to delete any existing key
        try? deleteAPIKey(forAccount: accountName)

        // Build the query dictionary
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        let status = SecItemAdd(query as CFDictionary, nil)

        guard status == errSecSuccess else {
            throw KeychainError.unhandledError(status: status)
        }

        Self.cacheQueue.sync {
            Self.apiKeyCache[cacheKey(forAccount: accountName)] = apiKey
        }
    }

    /// Loads the API key from the keychain
    /// - Returns: The API key string, or nil if not found
    /// - Throws: KeychainError if the load operation fails
    public func loadAPIKey() throws -> String? {
        try loadAPIKey(forAccount: accountName)
    }

    /// Loads the API key from a specific account slot in the keychain.
    /// - Parameter accountName: The account name slot for the key
    /// - Returns: The API key string, or nil if not found
    public func loadAPIKey(forAccount accountName: String) throws -> String? {
        if let cached = Self.cacheQueue.sync(execute: { Self.apiKeyCache[cacheKey(forAccount: accountName)] }) {
            return cached
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let apiKey = String(data: data, encoding: .utf8) else {
                throw KeychainError.invalidData
            }
            Self.cacheQueue.sync {
                Self.apiKeyCache[cacheKey(forAccount: accountName)] = apiKey
            }
            return apiKey

        case errSecItemNotFound:
            _ = Self.cacheQueue.sync {
                Self.apiKeyCache.removeValue(forKey: cacheKey(forAccount: accountName))
            }
            return nil

        default:
            throw KeychainError.unhandledError(status: status)
        }
    }

    /// Deletes the API key from the keychain
    /// - Throws: KeychainError if the delete operation fails
    public func deleteAPIKey() throws {
        try deleteAPIKey(forAccount: accountName)
    }

    /// Deletes the API key from a specific account slot in the keychain.
    /// - Parameter accountName: The account name slot for the key
    public func deleteAPIKey(forAccount accountName: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName
        ]

        let status = SecItemDelete(query as CFDictionary)

        // It's not an error if the item doesn't exist
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unhandledError(status: status)
        }

        _ = Self.cacheQueue.sync {
            Self.apiKeyCache.removeValue(forKey: cacheKey(forAccount: accountName))
        }
    }

    /// Checks if an API key is currently stored in the keychain
    /// - Returns: true if a key exists, false otherwise
    public func hasAPIKey() -> Bool {
        hasAPIKey(forAccount: accountName)
    }

    /// Checks if an API key is currently stored in a specific account slot.
    /// - Parameter accountName: The account name slot for the key
    /// - Returns: true if a key exists, false otherwise
    public func hasAPIKey(forAccount accountName: String) -> Bool {
        if Self.cacheQueue.sync(execute: { Self.apiKeyCache[cacheKey(forAccount: accountName)] != nil }) {
            return true
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecReturnData as String: false,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess
    }

    /// Updates an existing API key or creates it if it doesn't exist
    /// - Parameter apiKey: The new API key to store
    /// - Throws: KeychainError if the operation fails
    public func updateAPIKey(_ apiKey: String) throws {
        try updateAPIKey(apiKey, forAccount: accountName)
    }

    /// Updates an existing API key or creates it if it doesn't exist for a specific account slot.
    /// - Parameters:
    ///   - apiKey: The new API key to store
    ///   - accountName: The account name slot for the key
    public func updateAPIKey(_ apiKey: String, forAccount accountName: String) throws {
        guard let data = apiKey.data(using: .utf8) else {
            throw KeychainError.invalidData
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)

        if status == errSecItemNotFound {
            // Item doesn't exist, create it instead
            try saveAPIKey(apiKey, forAccount: accountName)
        } else if status != errSecSuccess {
            throw KeychainError.unhandledError(status: status)
        } else {
            Self.cacheQueue.sync {
                Self.apiKeyCache[cacheKey(forAccount: accountName)] = apiKey
            }
        }
    }

    private func cacheKey(forAccount accountName: String) -> String {
        "\(serviceName)::\(accountName)"
    }
}
