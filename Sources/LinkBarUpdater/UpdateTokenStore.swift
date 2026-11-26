import Foundation
import Security

/// Where the update access key lives. Tests inject an in-memory store. The app uses the Keychain.
public protocol UpdateTokenStore: Sendable {
    /// The stored key, or nil when there is none or it cannot be read.
    func read() -> String?
    /// Adds or replaces the key.
    func write(_ token: String) throws
    /// Removes the key. Removing an absent key is not an error.
    func delete() throws
}

/// The app's own generic password item in the login keychain.
public struct KeychainUpdateTokenStore: UpdateTokenStore {
    static let service = "net.smcleod.linkbar.update-token"
    static let account = "beta-access"

    public init() {}

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
    }

    public func read() -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func write(_ token: String) throws {
        try delete()
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrLabel as String] = "LinkBar update access key"
        try check(SecItemAdd(item as CFDictionary, nil))
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "The Keychain refused the key: \(reason)"])
        }
    }
}
