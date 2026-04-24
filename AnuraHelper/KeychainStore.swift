import Foundation
import Security

/// Small Keychain helper for storing sensitive auth artifacts.
///
/// - Uses `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
/// - Explicitly sets `kSecAttrSynchronizable = false`.
/// - Uses `kSecClassGenericPassword` items.
struct KeychainStore {
    enum KeychainError: Error {
        case invalidItemData
        case unexpectedStatus(OSStatus)
    }

    private let service: String

    nonisolated init(service: String = Bundle.main.bundleIdentifier ?? "AnuraHelper") {
        self.service = service
    }

    nonisolated func setString(_ value: String, account: String, accessible: CFString) throws {
        let data = Data(value.utf8)
        try setData(data, account: account, accessible: accessible)
    }

    nonisolated func setString(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        try setData(data, account: account, accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
    }

    nonisolated func getString(account: String) throws -> String? {
        guard let data = try getData(account: account) else {
            return nil
        }
        guard let value = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidItemData
        }
        return value
    }

    nonisolated func delete(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]

        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw KeychainError.unexpectedStatus(status)
    }

    // MARK: - Private

    private nonisolated func setData(_ data: Data, account: String, accessible: CFString) throws {
        // Try update first
        let updateQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessible
        ]

        let updateStatus = SecItemUpdate(updateQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus != errSecItemNotFound {
            throw KeychainError.unexpectedStatus(updateStatus)
        }

        // Add
        var addQuery = updateQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = accessible

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }

    private nonisolated func getData(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data = item as? Data else {
            throw KeychainError.invalidItemData
        }
        return data
    }
}

/// Purpose-built storage for DeepAffex refresh tokens.
nonisolated enum RefreshTokenStore {
    private static let keychain = KeychainStore(service: Bundle.main.bundleIdentifier ?? "AnuraHelper")

    /// Keyed by `User.key` (orgName + region tag).
    private static func account(for userKey: String) -> String {
        return "refreshToken:\(userKey)"
    }

    static func save(_ refreshToken: String, for userKey: String) throws {
        // Refresh token requires the device to be unlocked.
        try keychain.setString(refreshToken, account: account(for: userKey), accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
    }

    static func load(for userKey: String) throws -> String? {
        try keychain.getString(account: account(for: userKey))
    }

    static func delete(for userKey: String) throws {
        try keychain.delete(account: account(for: userKey))
    }
}

/// Purpose-built storage for DeepAffex access tokens (Bearer token).
nonisolated enum AccessTokenStore {
    private static let keychain = KeychainStore(service: Bundle.main.bundleIdentifier ?? "AnuraHelper")

    /// Keyed by `User.key` (orgName + region tag).
    private static func account(for userKey: String) -> String {
        return "accessToken:\(userKey)"
    }

    static func save(_ token: String, for userKey: String) throws {
        // Access tokens can be used in background; allow AfterFirstUnlock, but never sync off-device.
        try keychain.setString(token, account: account(for: userKey), accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
    }

    static func load(for userKey: String) throws -> String? {
        try keychain.getString(account: account(for: userKey))
    }

    static func delete(for userKey: String) throws {
        try keychain.delete(account: account(for: userKey))
    }
}