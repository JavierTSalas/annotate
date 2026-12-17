import AnnotateCore
import Foundation
import Security

/// Where the keys of the AI providers live. The app uses the Keychain; a test gets memory.
protocol AIKeyStoring: Sendable {
    func read(_ id: AIProviderID) -> String?
    func has(_ id: AIProviderID) -> Bool
    func save(_ key: String, for id: AIProviderID) throws
    func delete(_ id: AIProviderID)
}

/// Keys in memory, for tests. Nothing reaches the Keychain.
final class MemoryAIKeyStore: AIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [AIProviderID: String] = [:]

    func read(_ id: AIProviderID) -> String? { lock.withLock { keys[id] } }
    func has(_ id: AIProviderID) -> Bool { read(id) != nil }
    func save(_ key: String, for id: AIProviderID) throws { lock.withLock { keys[id] = key } }
    func delete(_ id: AIProviderID) { _ = lock.withLock { keys.removeValue(forKey: id) } }
}

/// The keys in the login Keychain, behind `AIKeyStore.store`.
struct KeychainAIKeyStore: AIKeyStoring {
    func read(_ id: AIProviderID) -> String? { AIKeyStore.read(id) }
    func has(_ id: AIProviderID) -> Bool { AIKeyStore.has(id) }
    func save(_ key: String, for id: AIProviderID) throws { try AIKeyStore.save(key, for: id) }
    func delete(_ id: AIProviderID) { AIKeyStore.delete(id) }
}

/// The keys of OpenRouter and of an OpenAI-compatible endpoint, in the login Keychain.
///
/// A key is never in the settings file, never in a log and never on screen. Only a call of the
/// provider reads it. A test process never gets near the Keychain: `store` is memory there, and
/// the Keychain functions give nil and refuse a write, as for the Google sign-in (`KeychainTokenStore`).
enum AIKeyStore {
    /// The store of the app. Memory in a test process.
    static let store: any AIKeyStoring = isTesting ? MemoryAIKeyStore() : KeychainAIKeyStore()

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
    static func reader(for id: AIProviderID?, in store: any AIKeyStoring = AIKeyStore.store) -> @Sendable () -> String? {
        guard let id, id.takesKey else { return { nil } }
        return { store.read(id) }
    }
}
