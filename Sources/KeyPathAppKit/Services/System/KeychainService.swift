import Foundation
import KeyPathCore
import Security

/// Secure storage service for sensitive data using Keychain Services
final class KeychainService {
    @MainActor static let shared = KeychainService()

    private let serviceName = "com.keypath.app"

    private init() {}

    // MARK: - TCP Token Storage

    private let tcpTokenAccount = "tcp-auth-token"

    /// Store TCP authentication token securely in Keychain
    func storeTCPToken(_ token: String) throws {
        let tokenData = token.data(using: .utf8) ?? Data()

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: tcpTokenAccount,
            kSecValueData as String: tokenData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        // Delete existing item firs
        SecItemDelete(query as CFDictionary)

        // Add new item
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeyPathError.permission(.keychainSaveFailed(status: Int(status)))
        }

        AppLogger.shared.log("🔐 [Keychain] TCP token stored securely")
    }

    /// Retrieve TCP authentication token from Keychain
    func retrieveTCPToken() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: tcpTokenAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8)
        else {
            throw KeyPathError.permission(.keychainLoadFailed(status: Int(status)))
        }

        AppLogger.shared.log("🔐 [Keychain] TCP token retrieved")
        return token
    }

    /// Delete TCP authentication token from Keychain
    func deleteTCPToken() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: tcpTokenAccount
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyPathError.permission(.keychainDeleteFailed(status: Int(status)))
        }

        AppLogger.shared.log("🔐 [Keychain] TCP token deleted")
    }

    /// Check if TCP token exists in Keychain
    var hasTCPToken: Bool {
        do {
            return try retrieveTCPToken() != nil
        } catch {
            return false
        }
    }

    // MARK: - Retired AI Key

    /// Earlier versions asked for a Claude API key that nothing used. KeyPath no
    /// longer reads it; these only find and delete a key someone saved.
    private var retiredAIKeyQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: "claude-api-key"
        ]
    }

    /// Finds the item without reading the key itself.
    var hasRetiredAIKey: Bool {
        SecItemCopyMatching(retiredAIKeyQuery as CFDictionary, nil) == errSecSuccess
    }

    func deleteRetiredAIKey() throws {
        let status = SecItemDelete(retiredAIKeyQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyPathError.permission(.keychainDeleteFailed(status: Int(status)))
        }
        AppLogger.shared.log("🔐 [Keychain] Retired AI key deleted")
    }
}
