import AnnotateCore
import Foundation
import Security

/// The keys of OpenRouter and of an OpenAI-compatible endpoint, in the login Keychain.
///
/// A key is never in the settings file, never in a log and never on screen. Only a call of the
/// provider reads it. A test process never gets near the Keychain: a read gives nil and a
/// write fails, as for the Google sign-in (`KeychainTokenStore`).
enum AIKeyStore {
    static let service = "app.annotate.ai-provider"
    static let isTesting = NSClassFromString("XCTestCase") != nil

    struct Refused: Error, CustomStringConvertible {
        var description: String
    }

    private static func query(_ id: AIProviderID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.keychainAccount]
    }

    /// The key of a provider. Reads without a system dialog.
    static func read(_ id: AIProviderID) -> String? {
        if isTesting { return nil }
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q["u_AuthUI"] = "u_AuthUIF"
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    /// True when a key is stored. Reads no secret.
    static func has(_ id: AIProviderID) -> Bool {
        if isTesting { return false }
        var q = query(id)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q["u_AuthUI"] = "u_AuthUIF"
        var item: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess
    }

    static func save(_ key: String, for id: AIProviderID) throws {
        if isTesting { throw Refused(description: "A test must not change the Keychain.") }
        let data = Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let update = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        var add = query(id)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Refused(description: "The Keychain did not keep the key (\(status)).") }
    }

    static func delete(_ id: AIProviderID) {
        if isTesting { return }
        SecItemDelete(query(id) as CFDictionary)
    }

    /// The reader that a provider gets. It reads the Keychain only when a call needs the key.
    static func reader(for id: AIProviderID?) -> @Sendable () -> String? {
        guard let id, id.takesKey else { return { nil } }
        return { read(id) }
    }
}
