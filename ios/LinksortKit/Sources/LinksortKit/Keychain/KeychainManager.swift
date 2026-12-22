import Foundation
import Security

/// Protocol defining keychain operations for token management.
public protocol KeychainManaging: TokenProviding {
    @discardableResult func saveToken(_ token: String) -> Bool
    func getToken() -> String?
    @discardableResult func deleteToken() -> Bool
    func hasToken() -> Bool
}

public extension KeychainManaging {
    func currentToken() -> String? { getToken() }
    func hasToken() -> Bool { getToken() != nil }
}

/// Stores the Linksort bearer token in the Keychain, inside the access group
/// shared by the app, the Share Extension and the Safari Web Extension.
///
/// Reads are deliberately **not cached in memory**. The extensions run in their
/// own processes, which iOS keeps alive between invocations (the Safari native
/// messaging host for as long as Safari runs; the share sheet for a while after
/// it is dismissed). A cached copy there would outlive a sign-out or an account
/// switch made in the app, so every `getToken()` goes to the Keychain — the one
/// place all three processes agree on. A read costs well under a millisecond.
public final class KeychainManager: KeychainManaging, @unchecked Sendable {
    public static let shared = KeychainManager()

    private let service: String
    private let account: String
    private let accessGroup: String?
    private let lock = NSLock()

    /// - Parameters:
    ///   - accessGroup: Keychain access group. Pass `nil` to use the default
    ///     (private) keychain — useful in unit tests and on the simulator without
    ///     entitlements.
    ///   - service, account: Identify the item. The defaults are the app's; tests
    ///     pass their own so they never touch a real token.
    public init(
        accessGroup: String? = LinksortConfig.keychainAccessGroup,
        service: String = "com.linksort.Linksort",
        account: String = "bearer_token"
    ) {
        self.accessGroup = accessGroup
        self.service = service
        self.account = account
    }

    private func baseQuery(withGroup: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if withGroup, let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    @discardableResult
    public func saveToken(_ token: String) -> Bool {
        guard let data = token.data(using: .utf8) else { return false }
        lock.lock(); defer { lock.unlock() }
        // Replace rather than update so an item left in the other location (group
        // vs. private) by an older build can never shadow the new token.
        deleteLocked()
        var query = baseQuery(withGroup: true)
        query[kSecValueData as String] = data
        // Extensions must be able to read it while the device is locked (e.g. Share
        // Sheet from Lock Screen Safari) — "after first unlock" is the usual choice.
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        var status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecMissingEntitlement || status == errSecNoAccessForItem || status == errSecParam {
            // Fall back to the private keychain when the access group isn't provisioned.
            var fallback = baseQuery(withGroup: false)
            fallback[kSecValueData as String] = data
            fallback[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(fallback as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    public func getToken() -> String? {
        lock.lock(); defer { lock.unlock() }
        return readLocked(withGroup: true) ?? readLocked(withGroup: false)
    }

    private func readLocked(withGroup: Bool) -> String? {
        var query = baseQuery(withGroup: withGroup)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            return nil
        }
        return token
    }

    /// Removes the token from both the shared access group and the private
    /// keychain, so no process — app or extension — can still read it.
    @discardableResult
    public func deleteToken() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return deleteLocked()
    }

    @discardableResult
    private func deleteLocked() -> Bool {
        let a = SecItemDelete(baseQuery(withGroup: true) as CFDictionary)
        let b = SecItemDelete(baseQuery(withGroup: false) as CFDictionary)
        let ok: (OSStatus) -> Bool = { $0 == errSecSuccess || $0 == errSecItemNotFound || $0 == errSecMissingEntitlement || $0 == errSecNoAccessForItem }
        return ok(a) && ok(b)
    }
}

/// An in-memory keychain used by tests and previews.
public final class InMemoryKeychain: KeychainManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(token: String? = nil) { self.token = token }

    @discardableResult
    public func saveToken(_ token: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        self.token = token
        return true
    }

    public func getToken() -> String? {
        lock.lock(); defer { lock.unlock() }
        return token
    }

    @discardableResult
    public func deleteToken() -> Bool {
        lock.lock(); defer { lock.unlock() }
        token = nil
        return true
    }
}
