import Foundation

public enum SecretStoreError: Error, Equatable, Sendable {
    case encodingFailed
    case unexpectedStatus(Int32)
    case missing
}

public protocol SecretStore: Sendable {
    func save(account: String, secret: String) throws
    func load(account: String) throws -> String?
    func delete(account: String) throws
}

/// Keychain account names. Keep the original service so existing credentials survive the rename.
/// Never store these values in UserDefaults, a plist, or the repo.
public enum KeychainAccount {
    public static let service = "sh.raio.app"
    public static let openRouter = "provider.openrouter"
    public static let groq = "provider.groq"
    public static let gemini = "provider.gemini"
    public static let deepSeek = "provider.deepseek"
    public static let openCode = "provider.opencode"
    public static let custom = "provider.custom"

    public static func customProvider(_ id: String) -> String {
        "provider.custom.\(id)"
    }
}

public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func save(account: String, secret: String) throws {
        lock.lock()
        values[account] = secret
        lock.unlock()
    }

    public func load(account: String) throws -> String? {
        lock.lock()
        let value = values[account]
        lock.unlock()
        return value
    }

    public func delete(account: String) throws {
        lock.lock()
        values[account] = nil
        lock.unlock()
    }
}

#if os(macOS) && canImport(Security)
import Security

public struct KeychainSecretStore: SecretStore {
    public var service: String

    public init(service: String = KeychainAccount.service) {
        self.service = service
    }

    public func save(account: String, secret: String) throws {
        guard let data = secret.data(using: .utf8) else {
            throw SecretStoreError.encodingFailed
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let changes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SecretStoreError.unexpectedStatus(status) }

        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let added = SecItemAdd(item as CFDictionary, nil)
        if added == errSecDuplicateItem {
            let updated = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
            guard updated == errSecSuccess else { throw SecretStoreError.unexpectedStatus(updated) }
        } else if added != errSecSuccess {
            throw SecretStoreError.unexpectedStatus(added)
        }
    }

    public func load(account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.unexpectedStatus(status)
        }
        guard let data = item as? Data, let secret = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.encodingFailed
        }
        return secret
    }

    public func delete(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound || status == errSecSuccess {
            return
        }
        throw SecretStoreError.unexpectedStatus(status)
    }
}
#endif
