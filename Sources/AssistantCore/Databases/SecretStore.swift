import Foundation
import Security

/// Where connection strings are kept. Small, so tests can use memory.
public protocol SecretStore: Sendable {
    func read(_ account: String) throws -> String?
    func save(_ secret: String, for account: String) throws
    func delete(_ account: String) throws
}

/// The Mac's login Keychain. The items never go to iCloud or to another Mac.
public struct KeychainSecrets: SecretStore {
    public static let service = "Personal Assistant databases"
    private let service: String
    public init(service: String = KeychainSecrets.service) { self.service = service }

    private func item(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecAttrSynchronizable: false]
    }

    public func read(_ account: String) throws -> String? {
        var query = item(account), found: CFTypeRef?
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        let code = SecItemCopyMatching(query as CFDictionary, &found)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let data = found as? Data else { throw Self.problem(code) }
        return String(decoding: data, as: UTF8.self)
    }

    public func save(_ secret: String, for account: String) throws {
        let values: [CFString: Any] = [kSecValueData: Data(secret.utf8), kSecAttrLabel: "Personal Assistant: a project's database",
                                       kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var code = SecItemUpdate(item(account) as CFDictionary, values as CFDictionary)
        if code == errSecItemNotFound { code = SecItemAdd(item(account).merging(values) { $1 } as CFDictionary, nil) }
        guard code == errSecSuccess else { throw Self.problem(code) }
    }

    public func delete(_ account: String) throws {
        let code = SecItemDelete(item(account) as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else { throw Self.problem(code) }
    }

    private static func problem(_ code: OSStatus) -> AssistantError {
        let words = SecCopyErrorMessageString(code, nil) as String? ?? "code \(code)"
        return AssistantError("The Mac's Keychain, where the connection is kept, said no: \(words) Allow it when macOS asks, or connect the database again.")
    }
}

/// Keeps nothing after the program ends. For tests and made-up data.
public final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String] = [:]
    public init() {}
    public func read(_ account: String) -> String? { lock.withLock { secrets[account] } }
    public func save(_ secret: String, for account: String) { lock.withLock { secrets[account] = secret } }
    public func delete(_ account: String) { lock.withLock { secrets[account] = nil } }
}
