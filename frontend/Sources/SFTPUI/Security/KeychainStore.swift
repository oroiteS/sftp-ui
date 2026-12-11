import Foundation
import Security

/// Errors raised when interacting with the macOS Keychain.
public enum KeychainStoreError: Error, LocalizedError, Sendable {
    case unexpectedStatus(OSStatus)
    case encodingFailed

    /// Provides a readable description of the Keychain failure.
    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error (\(status))"
        case .encodingFailed:
            return "Failed to encode secret as UTF-8."
        }
    }
}

/// Kind of SSH secret stored per host in macOS Keychain.
public enum KeychainSecretKind: String, Sendable {
    case password
    case passphrase
}

/// Native `Security.framework` Keychain wrapper for SSH passwords and key passphrases.
public struct KeychainStore: Sendable {
    public let service: String

    /// Creates a `KeychainStore` scoped to a Keychain service identifier.
    public init(service: String = "com.sftpui.app.credentials") {
        self.service = service
    }

    /// Builds the Keychain account identifier for a host key and secret kind.
    public func accountName(for hostKey: String, kind: KeychainSecretKind) -> String {
        "\(hostKey)::\(kind.rawValue)"
    }

    /// Saves or updates a secret in the macOS Keychain. Passing an empty string deletes any stored secret.
    public func saveSecret(_ secret: String, for hostKey: String, kind: KeychainSecretKind) throws {
        if secret.isEmpty {
            try deleteSecret(for: hostKey, kind: kind)
            return
        }
        guard let data = secret.data(using: .utf8) else {
            throw KeychainStoreError.encodingFailed
        }
        let account = accountName(for: hostKey, kind: kind)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw KeychainStoreError.unexpectedStatus(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainStoreError.unexpectedStatus(addStatus)
        }
    }

    /// Reads a stored secret from the macOS Keychain, returning `nil` if absent.
    public func readSecret(for hostKey: String, kind: KeychainSecretKind) throws -> String? {
        let account = accountName(for: hostKey, kind: kind)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainStoreError.unexpectedStatus(status)
        }
        guard let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Deletes a stored secret from the macOS Keychain if present.
    public func deleteSecret(for hostKey: String, kind: KeychainSecretKind) throws {
        let account = accountName(for: hostKey, kind: kind)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainStoreError.unexpectedStatus(status)
        }
    }

    /// Removes both password and passphrase secrets associated with a host key.
    public func deleteAllSecrets(for hostKey: String) {
        try? deleteSecret(for: hostKey, kind: .password)
        try? deleteSecret(for: hostKey, kind: .passphrase)
    }

    /// Performs a non-destructive write/read/delete sentinel probe to verify macOS Keychain availability.
    public func checkAvailability() -> (available: Bool, detail: String) {
        let probeHostKey = "__sftpui_keychain_health_probe__"
        let sentinel = "ok-\(UUID().uuidString)"
        do {
            try saveSecret(sentinel, for: probeHostKey, kind: .password)
            let readBack = try readSecret(for: probeHostKey, kind: .password)
            try deleteSecret(for: probeHostKey, kind: .password)
            if readBack == sentinel {
                return (true, "macOS Keychain read/write verified")
            }
            return (false, "Keychain read-back mismatch")
        } catch {
            try? deleteSecret(for: probeHostKey, kind: .password)
            return (false, error.localizedDescription)
        }
    }
}
